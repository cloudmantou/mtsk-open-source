-- Non-blocking background subprocess workers for hjmy.koplugin:
-- 1) Sliding-window chapter prefetcher
-- 2) Silent reading-progress writer (prevents UI freezes when phone screen is locked)

local ok_ffiutil, ffiutil = pcall(require, "ffi/util")
local api = require("hjmy_api")
local cache_mod = require("hjmy_cache")
local lfs = cache_mod.lfs

local M = {}
M.__index = M

function M.new(ui_manager)
    local self = setmetatable({}, M)
    self.ui_manager = ui_manager
    self.active_pid = nil
    self.poll_task = nil
    self.generation = 0
    self.sync_pid = nil
    self.sync_poll_task = nil
    self.sync_generation = 0
    return self
end

function M:has_subprocess()
    return ok_ffiutil and ffiutil ~= nil and type(ffiutil.runInSubProcess) == "function" and type(ffiutil.isSubProcessDone) == "function"
end

local function terminate_pid(pid)
    if not pid or not ok_ffiutil or not ffiutil then
        return
    end
    if ffiutil.terminateSubProcess then
        pcall(ffiutil.terminateSubProcess, pid)
    end
    if ffiutil.isSubProcessDone then
        pcall(ffiutil.isSubProcessDone, pid, true)
    end
end

function M:cancel_prefetch()
    self.generation = self.generation + 1
    if self.poll_task and self.ui_manager then
        self.ui_manager:unschedule(self.poll_task)
        self.poll_task = nil
    end
    if self.active_pid then
        terminate_pid(self.active_pid)
        self.active_pid = nil
    end
end

function M:cancel_sync()
    self.sync_generation = self.sync_generation + 1
    if self.sync_poll_task and self.ui_manager then
        self.ui_manager:unschedule(self.sync_poll_task)
        self.sync_poll_task = nil
    end
    if self.sync_pid then
        terminate_pid(self.sync_pid)
        self.sync_pid = nil
    end
end

function M:cancel()
    self:cancel_prefetch()
    self:cancel_sync()
end

function M:is_sync_running()
    return self.sync_pid ~= nil
end

function M:_schedule_reap(pid, gen)
    if not self.ui_manager or not self:has_subprocess() then
        return
    end
    local function poll()
        if self.generation ~= gen or self.active_pid ~= pid then
            return
        end
        local done = ffiutil.isSubProcessDone(pid)
        if done then
            self.active_pid = nil
            self.poll_task = nil
        else
            self.poll_task = poll
            self.ui_manager:scheduleIn(1.0, poll)
        end
    end
    self.poll_task = poll
    self.ui_manager:scheduleIn(1.0, poll)
end

-- Schedule non-blocking prefetch of chapters [current_index + 1 .. current_index + count].
function M:start(opts)
    self:cancel_prefetch()

    local count = math.max(0, math.floor(tonumber(opts.count) or 3))
    if count <= 0 or not self:has_subprocess() then
        return false
    end

    local cache = opts.cache
    local book_id = opts.book_id
    local current_index = math.floor(tonumber(opts.current_index) or 0)
    local total_chapters = math.floor(tonumber(opts.total_chapters) or 0)
    local base_url = opts.base_url
    local user_agent = opts.user_agent
    local root_dir = cache.root_dir

    local targets = {}
    for step = 1, count do
        local idx = current_index + step
        if total_chapters > 0 and idx >= total_chapters then
            break
        end
        if not cache:has_chapter(book_id, idx) then
            targets[#targets + 1] = idx
        end
    end
    if #targets == 0 then
        return false
    end

    local gen = self.generation
    local ok_pid, pid = pcall(ffiutil.runInSubProcess, function()
        local worker_cache = cache_mod.new(root_dir)
        local state_file = worker_cache:state_path(book_id)
        for i, idx in ipairs(targets) do
            -- Abort if the book cache was cleared or migrated by a source switch.
            if lfs.attributes(state_file, "mode") ~= "file" then
                break
            end
            if not worker_cache:has_chapter(book_id, idx) then
                local data, err = api.fetch_chapter(base_url, book_id, idx, {
                    timeout = 20,
                    user_agent = user_agent,
                })
                if lfs.attributes(state_file, "mode") ~= "file" then
                    break
                end
                if data and type(data.text) == "string" then
                    worker_cache:write_chapter(book_id, idx, data)
                elseif err and (err.network or err.status == 401 or err.status == 403 or err.status == 503) then
                    -- Phone stopped sharing or disconnected; stop prefetching immediately.
                    break
                end
            end
            if i < #targets and ffiutil.usleep then
                ffiutil.usleep(200000) -- 200ms gentle pacing between chapters
            end
        end
    end, false)

    if ok_pid and pid then
        self.active_pid = pid
        self:_schedule_reap(pid, gen)
        return true
    end
    return false
end

-- Run silent reading-progress sync inside a background subprocess so page turns
-- on e-ink never stall even when the phone screen is locked or unreachable.
function M:sync_progress_async(opts, on_complete)
    if not self.ui_manager or not self:has_subprocess() then
        return false
    end
    self:cancel_sync()

    local cache = opts.cache
    local book_id = opts.book_id
    local base_url = opts.base_url
    local params = opts.params
    local timeout = tonumber(opts.timeout) or 4
    local user_agent = opts.user_agent
    local root_dir = cache.root_dir

    cache:clear_sync_result(book_id)
    local gen = self.sync_generation

    local ok_pid, pid = pcall(ffiutil.runInSubProcess, function()
        local worker_cache = cache_mod.new(root_dir)
        local res, err = api.save_progress(base_url, params, {
            timeout = timeout,
            user_agent = user_agent,
        })
        if not err and res and res.ok then
            worker_cache:write_sync_result(book_id, {
                ok = true,
                revision = tostring(res.revision or params.base_revision or ""),
                index = params.index,
                offset = params.offset,
            })
        else
            local e = err or {}
            worker_cache:write_sync_result(book_id, {
                ok = false,
                status = tonumber(e.status) or 0,
                code = tostring(e.code or ""),
                message = tostring(e.message or ""),
                network = e.network == true,
            })
        end
    end, false)

    if not ok_pid or not pid then
        return false
    end

    self.sync_pid = pid
    local function poll()
        if self.sync_generation ~= gen or self.sync_pid ~= pid then
            return
        end
        local done = ffiutil.isSubProcessDone(pid)
        if done then
            self.sync_pid = nil
            self.sync_poll_task = nil
            local result = cache:consume_sync_result(book_id)
            if on_complete then
                on_complete(result)
            end
        else
            self.sync_poll_task = poll
            self.ui_manager:scheduleIn(0.4, poll)
        end
    end
    self.sync_poll_task = poll
    self.ui_manager:scheduleIn(0.4, poll)
    return true
end

return M
