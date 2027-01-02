//
//  LANKOReaderPluginBundle.swift
//  mtsk
//
//  纯 Foundation 的 KOReader 流式同步插件（hjmy.koplugin）内置打包器。
//  由 tools/sync_koreader_plugin_bundle.py 从 koreader/hjmy.koplugin/*.lua 生成并校验一致。
//

import Foundation

enum LANKOReaderPluginBundle {
    static let version = "1.3.0"
    static let archiveFileName = "hjmy.koplugin.zip"
    static let pluginDirectoryName = "hjmy.koplugin"
    static let downloadContentDisposition = "attachment; filename=\"hjmy.koplugin.zip\""

    struct SourceFile: Equatable, Sendable {
        let relativePath: String
        let content: String
    }

    static let files: [SourceFile] = [
        SourceFile(
            relativePath: "hjmy.koplugin/_meta.lua",
            content: #"""
local _ = require("gettext")

return {
    name = "hjmy",
    fullname = _("红笺墨语"),
    description = _("直连红笺墨语（HJMY）局域网服务，免全本下载即开即读，滑动窗口按需缓存后续章节，支持在线书换源、后台无阻塞进度同步与插件在线自更新。"),
    version = "1.3.0",
}

"""#
        ),
        SourceFile(
            relativePath: "hjmy.koplugin/hjmy_api.lua",
            content: #"""
-- HTTP/JSON client for HJMY LAN reading API (/api/v1/*)
-- Zero external dependencies beyond KOReader's bundled luasocket, ltn12, and json.

local http = require("socket.http")
local ltn12 = require("ltn12")
local json = require("json")
local ok_socketutil, socketutil = pcall(require, "socketutil")

local M = {}

M.CLIENT_HEADER = "koreader/1.0"
M.DEFAULT_TIMEOUT = 15

function M.normalize_base_url(raw)
    if type(raw) ~= "string" then
        return nil
    end
    local trimmed = raw:gsub("^%s+", ""):gsub("%s+$", "")
    if trimmed == "" then
        return nil
    end
    if not trimmed:match("^https?://") then
        trimmed = "http://" .. trimmed
    end
    -- Strip trailing path/slash if user accidentally pasted `/opds` or `/`
    local scheme, authority = trimmed:match("^(https?)://([^/%?#]+)")
    if not scheme or not authority or authority == "" then
        return nil
    end
    return scheme .. "://" .. authority
end

function M.extract_authority(base_url)
    if type(base_url) ~= "string" then
        return nil
    end
    return base_url:match("^https?://([^/%?#]+)")
end

function M.sanitize_json(value)
    if value == nil or value == json.null then
        return nil
    end
    local t = type(value)
    if t == "function" or t == "userdata" or t == "thread" then
        return nil
    end
    if t ~= "table" then
        return value
    end
    local out = {}
    for k, v in pairs(value) do
        local clean = M.sanitize_json(v)
        if clean ~= nil then
            out[k] = clean
        end
    end
    return out
end

local function decode_json_safe(body)
    if type(body) ~= "string" or body == "" then
        return nil
    end
    local ok, parsed
    if type(json.decode) == "table" and json.decode.simple then
        ok, parsed = pcall(json.decode, body, json.decode.simple)
    else
        ok, parsed = pcall(json.decode, body)
    end
    if not ok then
        return nil
    end
    return M.sanitize_json(parsed)
end

function M.build_user_agent(platform_hint)
    local suffix = ""
    if type(platform_hint) == "string" and platform_hint ~= "" then
        local safe = platform_hint:gsub("[^%w%s%._%-]", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if safe ~= "" then
            suffix = " (" .. safe .. ")"
        end
    end
    return "KOReader/hjmy.koplugin/1.3" .. suffix
end

-- Low-level POST JSON helper.
-- Returns: data_table_or_nil, err_table_or_nil
-- err_table = { status = number, code = string, message = string, network = boolean, payload = table|nil }
function M.post_json(base_url, route, payload, opts)
    opts = opts or {}
    local normalized = M.normalize_base_url(base_url)
    local authority = M.extract_authority(normalized)
    if not normalized or not authority then
        return nil, { status = 0, code = "invalid_url", message = "服务器地址格式无效，请填写如 192.168.1.5:9876。", network = false }
    end

    local ok_enc, encoded = pcall(json.encode, payload or {})
    if not ok_enc or type(encoded) ~= "string" then
        return nil, { status = 0, code = "encode_failed", message = "请求编码失败。", network = false }
    end
    -- Lua empty table encodes as "[]" in some JSON encoders; force JSON object "{}" for empty payloads.
    if encoded == "[]" then
        encoded = "{}"
    end

    local response_chunks = {}
    local req_timeout = tonumber(opts.timeout) or M.DEFAULT_TIMEOUT
    local prev_timeout = http.TIMEOUT
    http.TIMEOUT = req_timeout
    if ok_socketutil and socketutil and socketutil.set_timeout then
        pcall(socketutil.set_timeout, socketutil, req_timeout, req_timeout + 5)
    end

    local ok_req, result, status_code = pcall(http.request, {
        url = normalized .. route,
        method = "POST",
        headers = {
            ["Host"] = authority,
            ["Content-Type"] = "application/json; charset=utf-8",
            ["Content-Length"] = tostring(#encoded),
            ["X-HJMY-Client"] = M.CLIENT_HEADER,
            ["User-Agent"] = opts.user_agent or M.build_user_agent(opts.platform_hint),
            ["Connection"] = "close",
        },
        source = ltn12.source.string(encoded),
        sink = ltn12.sink.table(response_chunks),
    })

    http.TIMEOUT = prev_timeout
    if ok_socketutil and socketutil and socketutil.reset_timeout then
        pcall(socketutil.reset_timeout, socketutil)
    end

    if not ok_req then
        return nil, {
            status = 0,
            code = "network",
            message = "连接红笺墨语失败：" .. tostring(result),
            network = true,
        }
    end

    local numeric_status = tonumber(status_code)
    if not result or not numeric_status then
        local reason = tostring(status_code or "连接失败")
        local msg = "无法连接手机上的红笺墨语，请确认已开启「局域网阅读」且在同一 Wi-Fi。"
        if reason:lower():find("timeout") then
            msg = "连接红笺墨语超时，请检查手机是否仍在运行局域网共享。"
        end
        return nil, {
            status = 0,
            code = "network",
            message = msg,
            network = true,
        }
    end

    local body = table.concat(response_chunks)
    local parsed = decode_json_safe(body)

    if numeric_status < 200 or numeric_status >= 300 then
        local err_msg = (type(parsed) == "table" and type(parsed.error) == "string" and parsed.error)
            or ("请求失败（HTTP " .. tostring(numeric_status) .. "）。")
        local err_code = (type(parsed) == "table" and type(parsed.code) == "string" and parsed.code) or ""
        return nil, {
            status = numeric_status,
            code = err_code,
            message = err_msg,
            network = false,
            payload = type(parsed) == "table" and parsed or nil,
        }
    end

    if type(parsed) ~= "table" then
        return nil, {
            status = numeric_status,
            code = "invalid_json",
            message = "红笺墨语返回了无法解析的数据。",
            network = false,
        }
    end

    return parsed, nil
end

function M.fetch_session(base_url, query_or_opts, maybe_opts)
    local body = {}
    local opts = maybe_opts
    if type(query_or_opts) == "string" then
        if query_or_opts ~= "" then
            body.query = query_or_opts
        end
    elseif type(query_or_opts) == "table" and maybe_opts == nil then
        opts = query_or_opts
    end
    return M.post_json(base_url, "/api/v1/session", body, opts)
end

function M.fetch_plugin_bundle(base_url, opts)
    return M.post_json(base_url, "/api/v1/koreader/plugin", {}, opts)
end

function M.fetch_catalog(base_url, book_id, refresh, opts)
    local body = { bookId = book_id }
    if refresh then
        body.refresh = true
    end
    return M.post_json(base_url, "/api/v1/catalog", body, opts)
end

function M.fetch_chapter(base_url, book_id, index, opts)
    return M.post_json(base_url, "/api/v1/chapter", {
        bookId = book_id,
        index = index,
        position = 0,
    }, opts)
end

function M.save_progress(base_url, params, opts)
    return M.post_json(base_url, "/api/v1/progress", {
        bookId = params.book_id,
        index = params.index,
        offset = params.offset,
        contentRevision = params.content_revision,
        baseRevision = params.base_revision,
    }, opts)
end

function M.fetch_source_candidates(base_url, book_id, refresh, opts)
    local body = { bookId = book_id }
    if refresh then
        body.refresh = true
    end
    return M.post_json(base_url, "/api/v1/sources/candidates", body, opts)
end

function M.switch_source(base_url, params, opts)
    local body = {
        bookId = params.book_id,
        candidateId = params.candidate_id,
        overwrite = params.overwrite == true,
    }
    if params.chapter_index ~= nil then
        body.chapterIndex = math.floor(tonumber(params.chapter_index) or 0)
    end
    if params.chapter_fraction ~= nil then
        local frac = tonumber(params.chapter_fraction)
        if frac and frac > 0 then
            body.chapterFraction = math.max(0, math.min(1, frac))
        end
    end
    return M.post_json(base_url, "/api/v1/sources/switch", body, opts)
end

return M

"""#
        ),
        SourceFile(
            relativePath: "hjmy.koplugin/hjmy_cache.lua",
            content: #"""
-- Disk sliding-window chapter cache and per-book state store for hjmy.koplugin.
-- Keeps ONLY [current_index - window_before .. current_index + window_after] on disk,
-- and renders the active chapter into one stable XHTML file per book so KOReader preserves
-- per-book typography (.sdr settings) across chapter transitions and source switches.

local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs or type(lfs) ~= "table" then
    lfs = require("lfs")
end
local json = require("json")
local ok_ffiutil, ffiutil = pcall(require, "ffi/util")

local M = {}
M.__index = M
M.lfs = lfs

M.DEFAULT_WINDOW_BEFORE = 1
M.DEFAULT_WINDOW_AFTER = 3
M.MAX_WINDOW_AFTER = 50

local function sanitize_id(value)
    if type(value) ~= "string" then
        return "unknown"
    end
    local safe = value:gsub("[^%w_%-]", "")
    if safe == "" then
        return "unknown"
    end
    return safe
end

local function ensure_dir(path)
    if not path or path == "" then
        return false
    end
    if lfs.attributes(path, "mode") == "directory" then
        return true
    end
    if ok_ffiutil and ffiutil and ffiutil.makePath then
        local ok = pcall(ffiutil.makePath, path)
        if ok and lfs.attributes(path, "mode") == "directory" then
            return true
        end
    end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and parent ~= path then
        ensure_dir(parent)
    end
    lfs.mkdir(path)
    return lfs.attributes(path, "mode") == "directory"
end

local function write_file_atomic(path, content)
    local parent = path:match("^(.*)/[^/]+$")
    if parent then
        ensure_dir(parent)
    end
    local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(10000, 99999))
    local f, err = io.open(tmp, "wb")
    if not f then
        return false, err
    end
    local ok_w, werr = f:write(content)
    f:close()
    if not ok_w then
        os.remove(tmp)
        return false, werr
    end
    os.remove(path)
    local ok_r, rerr = os.rename(tmp, path)
    if not ok_r then
        os.remove(tmp)
        return false, rerr
    end
    return true
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local content = f:read("*a")
    f:close()
    return content
end

local function remove_tree(path)
    local mode = lfs.attributes(path, "mode")
    if not mode then
        return
    end
    if mode ~= "directory" then
        os.remove(path)
        return
    end
    if ok_ffiutil and ffiutil and ffiutil.purgeDir then
        pcall(ffiutil.purgeDir, path)
        return
    end
    for entry in lfs.dir(path) do
        if entry ~= "." and entry ~= ".." then
            remove_tree(path .. "/" .. entry)
        end
    end
    lfs.rmdir(path)
end

function M.new(root_dir)
    local self = setmetatable({}, M)
    self.root_dir = (root_dir or "."):gsub("/+$", "")
    self.books_dir = self.root_dir .. "/books"
    self.chapters_dir = self.root_dir .. "/chapters"
    ensure_dir(self.books_dir)
    ensure_dir(self.chapters_dir)
    return self
end

function M:book_xhtml_path(book_id)
    local safe = sanitize_id(book_id)
    return self.books_dir .. "/" .. safe .. ".xhtml"
end

function M:book_sdr_path(book_id)
    local safe = sanitize_id(book_id)
    return self.books_dir .. "/" .. safe .. ".sdr"
end

-- Identify whether a KOReader document file path belongs to hjmy.koplugin.
-- Returns book_id or nil.
function M:book_id_for_path(file_path)
    if type(file_path) ~= "string" then
        return nil
    end
    local normalized_file = file_path:gsub("\\", "/")
    local normalized_books = self.books_dir:gsub("\\", "/")
    local prefix = normalized_books .. "/"
    if normalized_file:sub(1, #prefix) ~= prefix then
        return nil
    end
    local tail = normalized_file:sub(#prefix + 1)
    local id = tail:match("^([%w_%-]+)%.xhtml$")
    return id
end

function M:book_dir(book_id)
    return self.chapters_dir .. "/" .. sanitize_id(book_id)
end

function M:chapter_path(book_id, index)
    return self:book_dir(book_id) .. "/ch_" .. tostring(math.floor(tonumber(index) or 0)) .. ".json"
end

function M:state_path(book_id)
    return self:book_dir(book_id) .. "/book.json"
end

function M:sync_result_path(book_id)
    return self:book_dir(book_id) .. "/sync_result.json"
end

function M:clear_sync_result(book_id)
    os.remove(self:sync_result_path(book_id))
end

function M:write_sync_result(book_id, result_table)
    if lfs.attributes(self:state_path(book_id), "mode") ~= "file" then
        return false
    end
    local ok, encoded = pcall(json.encode, result_table)
    if not ok or type(encoded) ~= "string" then
        return false
    end
    return write_file_atomic(self:sync_result_path(book_id), encoded)
end

function M:consume_sync_result(book_id)
    local path = self:sync_result_path(book_id)
    local raw = read_file(path)
    os.remove(path)
    if not raw or raw == "" then
        return nil
    end
    local ok, parsed = pcall(json.decode, raw)
    if not ok or type(parsed) ~= "table" then
        return nil
    end
    return parsed
end

function M:has_chapter(book_id, index)
    return lfs.attributes(self:chapter_path(book_id, index), "mode") == "file"
end

function M:read_chapter(book_id, index)
    local raw = read_file(self:chapter_path(book_id, index))
    if not raw or raw == "" then
        return nil
    end
    local ok, parsed = pcall(json.decode, raw)
    if not ok or type(parsed) ~= "table" or type(parsed.text) ~= "string" then
        return nil
    end
    return parsed
end

function M:write_chapter(book_id, index, chapter_payload)
    ensure_dir(self:book_dir(book_id))
    local record = {
        index = math.floor(tonumber(index) or 0),
        title = tostring(chapter_payload.title or ""),
        text = tostring(chapter_payload.text or ""),
        revision = tostring(chapter_payload.revision or ""),
        total = tonumber(chapter_payload.total) or 0,
        progressRevision = chapter_payload.progressRevision,
        cachedAt = os.time(),
    }
    local ok, encoded = pcall(json.encode, record)
    if not ok or type(encoded) ~= "string" then
        return false
    end
    return write_file_atomic(self:chapter_path(book_id, index), encoded)
end

function M:read_state(book_id)
    local raw = read_file(self:state_path(book_id))
    if not raw or raw == "" then
        return nil
    end
    local ok, parsed = pcall(json.decode, raw)
    if not ok or type(parsed) ~= "table" then
        return nil
    end
    return parsed
end

function M:write_state(book_id, state)
    ensure_dir(self:book_dir(book_id))
    local ok, encoded = pcall(json.encode, state)
    if not ok or type(encoded) ~= "string" then
        return false
    end
    return write_file_atomic(self:state_path(book_id), encoded)
end

function M:write_book_xhtml(book_id, xhtml_content)
    ensure_dir(self.books_dir)
    return write_file_atomic(self:book_xhtml_path(book_id), xhtml_content)
end

-- Copy per-book KOReader typography (.sdr) to a new bookId after source switch
-- without disrupting the currently open document before it closes.
function M:migrate_book_sdr(old_book_id, new_book_id)
    local old_safe = sanitize_id(old_book_id)
    local new_safe = sanitize_id(new_book_id)
    if old_safe == new_safe then
        return false
    end
    local old_sdr = self.books_dir .. "/" .. old_safe .. ".sdr"
    local new_sdr = self.books_dir .. "/" .. new_safe .. ".sdr"
    if lfs.attributes(old_sdr, "mode") ~= "directory" then
        return false
    end
    if lfs.attributes(new_sdr, "mode") ~= nil then
        return false
    end
    if not ensure_dir(new_sdr) then
        return false
    end
    local copied_any = false
    for entry in lfs.dir(old_sdr) do
        if entry ~= "." and entry ~= ".." then
            local src = old_sdr .. "/" .. entry
            if lfs.attributes(src, "mode") == "file" then
                local content = read_file(src)
                if content and write_file_atomic(new_sdr .. "/" .. entry, content) then
                    copied_any = true
                end
            end
        end
    end
    if not copied_any then
        remove_tree(new_sdr)
    end
    return copied_any
end

-- Clean up cached chapters, rendered XHTML, and sidecar .sdr for an old bookId
-- (called after the old document has closed).
function M:remove_book_cache(book_id, include_sdr)
    remove_tree(self:book_dir(book_id))
    os.remove(self:book_xhtml_path(book_id))
    if include_sdr then
        remove_tree(self:book_sdr_path(book_id))
    end
end

-- Evict cached chapters outside [current_index - window_before, current_index + window_after].
-- Returns number of removed chapter files.
function M:prune_window(book_id, current_index, window_after, window_before)
    local dir = self:book_dir(book_id)
    if lfs.attributes(dir, "mode") ~= "directory" then
        return 0
    end
    local cur = math.floor(tonumber(current_index) or 0)
    local before = math.max(0, math.floor(tonumber(window_before) or M.DEFAULT_WINDOW_BEFORE))
    local after = math.max(0, math.floor(tonumber(window_after) or M.DEFAULT_WINDOW_AFTER))
    local min_idx = cur - before
    local max_idx = cur + after
    local removed = 0

    for entry in lfs.dir(dir) do
        local ch_str = entry:match("^ch_(%d+)%.json$")
        if ch_str then
            local idx = tonumber(ch_str)
            if idx and (idx < min_idx or idx > max_idx) then
                os.remove(dir .. "/" .. entry)
                removed = removed + 1
            end
        elseif entry:match("%.tmp%.") then
            -- Clean up any interrupted temp files older than 5 minutes.
            local full = dir .. "/" .. entry
            local mtime = lfs.attributes(full, "modification") or 0
            if os.time() - mtime > 300 then
                os.remove(full)
            end
        end
    end
    return removed
end

-- Count how many consecutive chapters after `current_index` are currently cached locally.
function M:cached_ahead_count(book_id, current_index, max_lookahead, total_chapters)
    local cur = math.floor(tonumber(current_index) or 0)
    local limit = math.max(0, math.floor(tonumber(max_lookahead) or M.DEFAULT_WINDOW_AFTER))
    local count = 0
    for step = 1, limit do
        local idx = cur + step
        if total_chapters and total_chapters > 0 and idx >= total_chapters then
            break
        end
        if self:has_chapter(book_id, idx) then
            count = count + 1
        else
            break
        end
    end
    return count
end

function M:clear_all()
    remove_tree(self.chapters_dir)
    remove_tree(self.books_dir)
    ensure_dir(self.books_dir)
    ensure_dir(self.chapters_dir)
end

M.write_file_atomic = write_file_atomic

return M

"""#
        ),
        SourceFile(
            relativePath: "hjmy.koplugin/hjmy_prefetch.lua",
            content: #"""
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

"""#
        ),
        SourceFile(
            relativePath: "hjmy.koplugin/hjmy_xhtml.lua",
            content: #"""
-- Pure LuaJIT/Lua 5.1 UTF-8 <-> UTF-16 offset mapping and XHTML builder
-- Matches HJMY LANReadingContent / LANWebPage coordinate semantics:
-- - Paragraphs are non-empty lines matching `[^\r\n]+`
-- - Offsets are UTF-16 code unit indices into `chapter.text` (never splitting surrogate pairs)

local M = {}

function M.escape_xml(text)
    if type(text) ~= "string" then
        return ""
    end
    local cleaned = {}
    local i = 1
    local len = #text
    while i <= len do
        local b = text:byte(i)
        if b < 0x20 then
            if b == 0x09 or b == 0x0A or b == 0x0D then
                cleaned[#cleaned + 1] = string.char(b)
            end
            i = i + 1
        elseif b == 0x26 then
            cleaned[#cleaned + 1] = "&amp;"
            i = i + 1
        elseif b == 0x3C then
            cleaned[#cleaned + 1] = "&lt;"
            i = i + 1
        elseif b == 0x3E then
            cleaned[#cleaned + 1] = "&gt;"
            i = i + 1
        elseif b == 0x22 then
            cleaned[#cleaned + 1] = "&quot;"
            i = i + 1
        elseif b == 0x27 then
            cleaned[#cleaned + 1] = "&apos;"
            i = i + 1
        elseif b == 0x7F then
            i = i + 1
        else
            cleaned[#cleaned + 1] = string.char(b)
            i = i + 1
        end
    end
    return table.concat(cleaned)
end

-- Step one UTF-8 character starting at byte index `i`.
-- Returns: next_byte_index, utf16_units (1 for BMP, 2 for supplementary plane).
local function next_utf8_char(str, i, len)
    local b1 = str:byte(i)
    if b1 < 0x80 then
        return i + 1, 1
    elseif b1 >= 0xC2 and b1 <= 0xDF and i + 1 <= len then
        return i + 2, 1
    elseif b1 >= 0xE0 and b1 <= 0xEF and i + 2 <= len then
        return i + 3, 1
    elseif b1 >= 0xF0 and b1 <= 0xF4 and i + 3 <= len then
        return i + 4, 2
    end
    -- Fallback for malformed byte: advance 1 byte and count as 1 unit.
    return i + 1, 1
end

function M.utf16_length(str)
    if type(str) ~= "string" or str == "" then
        return 0
    end
    local i = 1
    local len = #str
    local units = 0
    while i <= len do
        local next_i, u = next_utf8_char(str, i, len)
        units = units + u
        i = next_i
    end
    return units
end

function M.codepoint_to_utf16(str, cp_offset)
    if type(str) ~= "string" or str == "" or not cp_offset or cp_offset <= 0 then
        return 0
    end
    local i = 1
    local len = #str
    local cp = 0
    local units = 0
    while i <= len and cp < cp_offset do
        local next_i, u = next_utf8_char(str, i, len)
        units = units + u
        cp = cp + 1
        i = next_i
    end
    return units
end

function M.utf16_to_codepoint(str, utf16_offset)
    if type(str) ~= "string" or str == "" or not utf16_offset or utf16_offset <= 0 then
        return 0
    end
    local i = 1
    local len = #str
    local cp = 0
    local units = 0
    while i <= len do
        local next_i, u = next_utf8_char(str, i, len)
        if units + u > utf16_offset then
            break
        end
        units = units + u
        cp = cp + 1
        i = next_i
    end
    return cp
end

-- Snap any proposed UTF-16 offset onto a valid Unicode scalar boundary in `str`.
function M.snap_utf16_offset(str, target_utf16)
    if type(str) ~= "string" or str == "" then
        return 0
    end
    local target = tonumber(target_utf16) or 0
    if target <= 0 then
        return 0
    end
    local i = 1
    local len = #str
    local units = 0
    while i <= len do
        local next_i, u = next_utf8_char(str, i, len)
        if units + u > target then
            return units
        end
        units = units + u
        i = next_i
    end
    return units
end

-- Parse chapter text into paragraph descriptors matching `[^\r\n]+` in UTF-16 coordinates.
-- Returns { paragraphs = { { raw, utf16_start, utf16_len, cp_len }, ... }, total_utf16 = N }.
function M.index_paragraphs(text)
    if type(text) ~= "string" or text == "" then
        return { paragraphs = {}, total_utf16 = 0 }
    end
    local paragraphs = {}
    local i = 1
    local len = #text
    local utf16_pos = 0
    while i <= len do
        local b = text:byte(i)
        if b == 0x0A or b == 0x0D then
            utf16_pos = utf16_pos + 1
            i = i + 1
        else
            local start_byte = i
            local start_utf16 = utf16_pos
            local cp_len = 0
            local p_utf16 = 0
            while i <= len do
                local cb = text:byte(i)
                if cb == 0x0A or cb == 0x0D then
                    break
                end
                local next_i, u = next_utf8_char(text, i, len)
                p_utf16 = p_utf16 + u
                cp_len = cp_len + 1
                utf16_pos = utf16_pos + u
                i = next_i
            end
            paragraphs[#paragraphs + 1] = {
                raw = text:sub(start_byte, i - 1),
                utf16_start = start_utf16,
                utf16_len = p_utf16,
                cp_len = cp_len,
            }
        end
    end
    return { paragraphs = paragraphs, total_utf16 = utf16_pos }
end

-- True when a paragraph already starts with ASCII spaces/tabs or U+3000 ideographic space,
-- so CSS text-indent: 2em is suppressed without altering character counts or UTF-16 offsets.
local function has_leading_indent(raw)
    if type(raw) ~= "string" or raw == "" then
        return false
    end
    local b1 = raw:byte(1)
    if b1 == 0x20 or b1 == 0x09 then
        return true
    end
    if b1 == 0xE3 and raw:byte(2) == 0x80 and raw:byte(3) == 0x80 then
        return true
    end
    return false
end

local CJK_HEADING_STRIP = {
    "\227\128\128", -- 　
    "\239\188\154", -- ：
    "\239\188\140", -- ，
    "\227\128\130", -- 。
    "\227\128\129", -- 、
    "\194\183",     -- ·
    "\239\188\136", -- （
    "\239\188\137", -- ）
    "\227\128\144", -- 【
    "\227\128\145", -- 】
    "\227\128\138", -- 《
    "\227\128\139", -- 》
    "\227\128\140", -- 「
    "\227\128\141", -- 」
    "\227\128\142", -- 『
    "\227\128\143", -- 』
    "\226\128\148", -- —
}

-- Normalize chapter title / first paragraph for duplicate-heading detection (ASCII + common CJK punctuation/spaces).
local function normalize_heading_text(raw)
    if type(raw) ~= "string" or raw == "" then
        return ""
    end
    local s = raw:gsub("%s+", ""):gsub("[%p%c]", "")
    for i = 1, #CJK_HEADING_STRIP do
        s = s:gsub(CJK_HEADING_STRIP[i], "")
    end
    return s:lower()
end

local function first_paragraph_duplicates_title(paragraphs, chapter_title)
    if type(paragraphs) ~= "table" or #paragraphs == 0 then
        return false
    end
    local norm_title = normalize_heading_text(chapter_title)
    if norm_title == "" then
        return false
    end
    local first_raw = paragraphs[1] and paragraphs[1].raw or ""
    if #first_raw > 180 then
        return false
    end
    local norm_first = normalize_heading_text(first_raw)
    return norm_first ~= "" and norm_first == norm_title
end

-- Build a clean XHTML 1.1 document for CREngine.
-- Includes a revision comment so file size/content changes cleanly on every chapter switch.
function M.build_xhtml(opts)
    local book_title = M.escape_xml(opts.book_title or "红笺墨语")
    local author = M.escape_xml(opts.author or "")
    local raw_chapter_title = opts.chapter_title or "未命名章节"
    local chapter_title = M.escape_xml(raw_chapter_title)
    local chapter_index = tonumber(opts.chapter_index) or 0
    local total_chapters = tonumber(opts.total_chapters) or 0
    local revision = M.escape_xml(tostring(opts.revision or "")):gsub("%-%-", "-")
    local stamp = tostring(opts.stamp or os.time())

    local indexed = M.index_paragraphs(opts.text or "")
    local skip_duplicate_heading = first_paragraph_duplicates_title(indexed.paragraphs, raw_chapter_title)
    local parts = {
        '<?xml version="1.0" encoding="UTF-8"?>\n',
        '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">\n',
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">\n',
        '  <head>\n',
        '    <title>', book_title, '</title>\n',
        '    <meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>\n',
        '    <meta name="DC.title" content="', book_title, '"/>\n',
    }
    if author ~= "" then
        parts[#parts + 1] = '    <meta name="DC.creator" content="'
        parts[#parts + 1] = author
        parts[#parts + 1] = '"/>\n'
    end
    parts[#parts + 1] = '    <style type="text/css">\n'
    parts[#parts + 1] = '      h1.hjmy-title { font-size: 1.25em; font-weight: bold; margin: 0.4em 0 0.75em 0; text-indent: 0; }\n'
    parts[#parts + 1] = '      p.hjmy-p { text-indent: 2em; margin: 0 0 0.55em 0; }\n'
    parts[#parts + 1] = '      p.hjmy-p-raw { text-indent: 0; margin: 0 0 0.55em 0; }\n'
    parts[#parts + 1] = '    </style>\n'
    parts[#parts + 1] = '  </head>\n'
    parts[#parts + 1] = '  <body>\n'
    if not skip_duplicate_heading then
        parts[#parts + 1] = '    <h1 class="hjmy-title">'
        parts[#parts + 1] = chapter_title
        parts[#parts + 1] = '</h1>\n'
    end

    for idx, para in ipairs(indexed.paragraphs) do
        local cls = has_leading_indent(para.raw) and "hjmy-p-raw" or "hjmy-p"
        parts[#parts + 1] = '    <p id="p'
        parts[#parts + 1] = tostring(idx)
        parts[#parts + 1] = '" class="'
        parts[#parts + 1] = cls
        parts[#parts + 1] = '">'
        parts[#parts + 1] = M.escape_xml(para.raw)
        parts[#parts + 1] = '</p>\n'
    end

    parts[#parts + 1] = '    <!-- hjmy-meta:'
    parts[#parts + 1] = tostring(chapter_index)
    parts[#parts + 1] = '/'
    parts[#parts + 1] = tostring(total_chapters)
    parts[#parts + 1] = ':'
    parts[#parts + 1] = revision
    parts[#parts + 1] = ':'
    parts[#parts + 1] = stamp
    parts[#parts + 1] = ' -->\n'
    parts[#parts + 1] = '  </body>\n'
    parts[#parts + 1] = '</html>\n'

    return table.concat(parts), indexed
end

-- Convert a 0..1 chapter fraction onto a valid UTF-16 scalar boundary.
function M.fraction_to_utf16(indexed, raw_text, fraction)
    local total = (indexed and indexed.total_utf16) or 0
    local frac = tonumber(fraction) or 0
    if total <= 0 or frac <= 0 then
        return 0
    end
    if frac >= 1 then
        return total
    end
    local approx = math.floor(frac * total + 0.5)
    return M.snap_utf16_offset(raw_text or "", approx)
end

-- Map HJMY UTF-16 offset -> { paragraph_index (1-based), cp_offset (0-based), fraction (0..1) }.
function M.locate_utf16(indexed, utf16_offset)
    local total = (indexed and indexed.total_utf16) or 0
    local paragraphs = (indexed and indexed.paragraphs) or {}
    if #paragraphs == 0 or total <= 0 then
        return { paragraph_index = 1, cp_offset = 0, fraction = 0 }
    end
    local offset = math.floor(tonumber(utf16_offset) or 0)
    if offset <= 0 then
        return { paragraph_index = 1, cp_offset = 0, fraction = 0 }
    end
    if offset >= total then
        local last = paragraphs[#paragraphs]
        return {
            paragraph_index = #paragraphs,
            cp_offset = last.cp_len,
            fraction = 1,
        }
    end

    local chosen_idx = 1
    local chosen_cp = 0
    for idx, para in ipairs(paragraphs) do
        local p_end = para.utf16_start + para.utf16_len
        if offset < para.utf16_start then
            chosen_idx = idx
            chosen_cp = 0
            break
        elseif offset <= p_end then
            chosen_idx = idx
            chosen_cp = M.utf16_to_codepoint(para.raw, offset - para.utf16_start)
            break
        else
            chosen_idx = idx
            chosen_cp = para.cp_len
        end
    end

    local fraction = offset / total
    if fraction < 0 then fraction = 0 end
    if fraction > 1 then fraction = 1 end
    return {
        paragraph_index = chosen_idx,
        cp_offset = chosen_cp,
        fraction = fraction,
    }
end

-- Extract the body prefix from a CREngine XPointer (e.g. "/html/body/h1[1]/text().0" -> "/html/body").
function M.xpointer_body_prefix(sample_xp)
    if type(sample_xp) ~= "string" then
        return "/html/body"
    end
    local prefix = sample_xp:match("^(.+/body)/") or sample_xp:match("^(/body)/")
    if prefix and prefix ~= "" then
        return prefix
    end
    if sample_xp:match("/body$") then
        return sample_xp
    end
    return "/html/body"
end

function M.build_target_xpointer(sample_xp, paragraph_index, cp_offset, indexed_text_node)
    local prefix = M.xpointer_body_prefix(sample_xp)
    local p_idx = math.max(1, math.floor(tonumber(paragraph_index) or 1))
    local c_off = math.max(0, math.floor(tonumber(cp_offset) or 0))
    if c_off > 0 then
        if indexed_text_node then
            return string.format("%s/p[%d]/text()[1].%d", prefix, p_idx, c_off)
        end
        return string.format("%s/p[%d]/text().%d", prefix, p_idx, c_off)
    end
    return string.format("%s/p[%d]", prefix, p_idx)
end

-- Convert CREngine XPointer + fallback page/total_pages back into a valid HJMY UTF-16 offset.
function M.xpointer_to_utf16(indexed, xpointer, current_page, page_count, raw_text)
    local paragraphs = (indexed and indexed.paragraphs) or {}
    local total = (indexed and indexed.total_utf16) or 0
    if total <= 0 or #paragraphs == 0 then
        return 0
    end

    local page = tonumber(current_page) or 1
    local count = tonumber(page_count) or 1

    if type(xpointer) == "string" and xpointer ~= "" then
        if (xpointer:match("/h1%b[]") or xpointer:match("/h1/") or xpointer:match("/h1$")) and page <= 1 then
            return 0
        end
        local p_str = xpointer:match("/p%[(%d+)%]")
        local p_idx = tonumber(p_str)
        if not p_idx and (xpointer:match("/p/text%(%)") or xpointer:match("/p%.") or xpointer:match("/p$")) then
            p_idx = 1
        end
        if p_idx and paragraphs[p_idx] then
            local para = paragraphs[p_idx]
            -- Support both CREngine forms: `/text().123`, `/text()[1].123`, and `/p[12].123`.
            local cp_str = xpointer:match("text%(%)%[%d+%]%.(%d+)")
                or xpointer:match("text%(%)%.(%d+)")
                or xpointer:match("/p%[%d+%]%.(%d+)")
            local cp_off = tonumber(cp_str) or 0
            if cp_off > para.cp_len then
                cp_off = para.cp_len
            end
            local local_utf16 = M.codepoint_to_utf16(para.raw, cp_off)
            return para.utf16_start + local_utf16
        end
    end

    -- Fallback: map page ratio onto a guaranteed valid UTF-16 boundary.
    if count <= 1 or page <= 1 then
        return 0
    end
    local ratio = (page - 1) / count
    if ratio < 0 then ratio = 0 end
    if ratio > 1 then ratio = 1 end
    local approx = math.floor(ratio * total)
    return M.snap_utf16_offset(raw_text or "", approx)
end

return M

"""#
        ),
        SourceFile(
            relativePath: "hjmy.koplugin/main.lua",
            content: #"""
-- 红笺墨语 (HJMY) KOReader 流式同步阅读插件
-- 能力：免全本下载即开即读、滑动窗口仅缓存当前章与后 N 章（默认 3 章）、在线书换源、双向阅读进度同步与冲突处理。

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")

local api = require("hjmy_api")
local cache_mod = require("hjmy_cache")
local lfs = cache_mod.lfs
local prefetch_mod = require("hjmy_prefetch")
local xhtml_mod = require("hjmy_xhtml")

-- Transient handoff across ReaderUI teardown/recreation (showReader / switchDocument / reloadDocument).
local PENDING_OPEN = {}

local function resolve_plugin_dir()
    local info = debug and debug.getinfo and debug.getinfo(1, "S")
    local src = (info and info.source) or ""
    if src:sub(1, 1) == "@" then
        src = src:sub(2)
    end
    src = src:gsub("\\", "/")
    local dir = src:match("^(.*)/[^/]+$")
    if dir and dir ~= "" and lfs.attributes(dir .. "/_meta.lua", "mode") == "file" then
        return dir
    end
    return nil
end

local PLUGIN_DIR = resolve_plugin_dir()
local meta = nil
if PLUGIN_DIR then
    local ok_meta, loaded_meta = pcall(dofile, PLUGIN_DIR .. "/_meta.lua")
    if ok_meta and type(loaded_meta) == "table" then
        meta = loaded_meta
    end
end

local HJMY = WidgetContainer:extend{
    name = "hjmy",
    is_doc_only = false,
}

local function detect_platform_hint()
    if Device.isKindle and Device:isKindle() then
        return "Kindle"
    elseif Device.isKobo and Device:isKobo() then
        return "Kobo"
    elseif Device.isAndroid and Device:isAndroid() then
        return "Android"
    elseif Device.isPocketBook and Device:isPocketBook() then
        return "PocketBook"
    end
    return tostring(Device.model or "KOReader")
end

function HJMY:init()
    self.settings_path = DataStorage:getSettingsDir() .. "/hjmy.lua"
    self.settings = LuaSettings:open(self.settings_path)
    self.cache = cache_mod.new(DataStorage:getFullDataDir() .. "/cache/hjmy")
    self.prefetch = prefetch_mod.new(UIManager)
    self.user_agent = api.build_user_agent(detect_platform_hint())
    self.plugin_version = tostring((meta and meta.version) or "1.2.0")
    self.remote_plugin_version = nil
    self.active_session = nil
    self.sync_timer = nil
    self.prefetch_timer = nil
    self.remote_check_timer = nil
    self.sync_fail_count = 0
    self.sync_backoff_until = 0
    self.hooks_installed = false
    self.orig_rolling_goto_rel = nil
    self.orig_paging_goto_rel = nil
    self.orig_ui_end_of_book = nil

    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function HJMY:getServerURL()
    local raw = self.settings:readSetting("server_url")
    return api.normalize_base_url(raw)
end

function HJMY:getPrefetchCount()
    local n = tonumber(self.settings:readSetting("prefetch_count"))
    if not n then
        return cache_mod.DEFAULT_WINDOW_AFTER
    end
    n = math.floor(n)
    local max_after = cache_mod.MAX_WINDOW_AFTER or 50
    if n < 1 then return 1 end
    if n > max_after then return max_after end
    return n
end

function HJMY:resetSyncBackoff()
    self.sync_fail_count = 0
    self.sync_backoff_until = 0
end

function HJMY:isAutoSyncEnabled()
    local v = self.settings:readSetting("auto_sync")
    if v == nil then
        return true
    end
    return v == true
end

function HJMY:apiOpts(timeout)
    return {
        timeout = timeout or api.DEFAULT_TIMEOUT,
        user_agent = self.user_agent,
    }
end

function HJMY:showToast(text, timeout)
    UIManager:show(InfoMessage:new{
        text = text,
        timeout = timeout or 2.5,
    })
end

function HJMY:onDispatcherRegisterActions()
    Dispatcher:registerAction("hjmy_open_shelf", {
        category = "none",
        event = "HJMYOpenShelf",
        title = _("红笺墨语：打开书架"),
        general = true,
    })
    Dispatcher:registerAction("hjmy_open_toc", {
        category = "none",
        event = "HJMYOpenTOC",
        title = _("红笺墨语：书籍目录"),
        reader = true,
    })
    Dispatcher:registerAction("hjmy_switch_source", {
        category = "none",
        event = "HJMYSwitchSource",
        title = _("红笺墨语：切换书源"),
        reader = true,
    })
    Dispatcher:registerAction("hjmy_next_chapter", {
        category = "none",
        event = "HJMYNextChapter",
        title = _("红笺墨语：下一章"),
        reader = true,
    })
    Dispatcher:registerAction("hjmy_prev_chapter", {
        category = "none",
        event = "HJMYPrevChapter",
        title = _("红笺墨语：上一章"),
        reader = true,
    })
    Dispatcher:registerAction("hjmy_sync_progress", {
        category = "none",
        event = "HJMYSyncProgress",
        title = _("红笺墨语：立即同步进度"),
        reader = true,
    })
end

function HJMY:onHJMYOpenShelf()
    self:openBookshelfFlow()
    return true
end

function HJMY:onHJMYOpenTOC()
    if self.active_session then
        self:showCatalogMenu()
    else
        self:showToast(_("当前打开的不是红笺墨语同步书籍。"))
    end
    return true
end

function HJMY:onHJMYSwitchSource()
    if not self.active_session then
        self:showToast(_("当前打开的不是红笺墨语同步书籍。"))
        return true
    end
    if self.active_session.state.kind ~= "online" then
        self:showToast(_("仅在线书籍支持切换书源。"))
        return true
    end
    self:showSourceSwitchFlow(false)
    return true
end

function HJMY:onHJMYNextChapter()
    if self.active_session then
        self:switchChapterRelative(1)
    end
    return true
end

function HJMY:onHJMYPrevChapter()
    if self.active_session then
        self:switchChapterRelative(-1)
    end
    return true
end

function HJMY:onHJMYSyncProgress()
    if self.active_session then
        self:syncProgressManual()
    else
        self:showToast(_("当前没有打开红笺墨语同步书籍。"))
    end
    return true
end

function HJMY:addToMainMenu(menu_items)
    local sub_items = {
        {
            text = _("打开红笺书架"),
            callback = function()
                self:openBookshelfFlow()
            end,
        },
        {
            text = _("继续上次阅读"),
            enabled_func = function()
                local last_id = self.settings:readSetting("last_book_id")
                return type(last_id) == "string" and last_id ~= ""
            end,
            callback = function()
                self:resumeLastBook()
            end,
        },
    }

    if self.ui and self.ui.document then
        sub_items[#sub_items + 1] = {
            text = _("红笺书籍目录"),
            enabled_func = function()
                return self.active_session ~= nil
            end,
            callback = function()
                self:showCatalogMenu()
            end,
        }
        sub_items[#sub_items + 1] = {
            text = _("切换书源（换源）"),
            enabled_func = function()
                return self.active_session ~= nil and self.active_session.state.kind == "online"
            end,
            callback = function()
                self:showSourceSwitchFlow(false)
            end,
        }
        sub_items[#sub_items + 1] = {
            text = _("上一章"),
            enabled_func = function()
                return self.active_session ~= nil and (self.active_session.state.index or 0) > 0
            end,
            callback = function()
                self:switchChapterRelative(-1)
            end,
        }
        sub_items[#sub_items + 1] = {
            text = _("下一章"),
            enabled_func = function()
                local s = self.active_session
                if not s then return false end
                local total = #(s.state.chapters or {})
                return (s.state.index or 0) + 1 < total
            end,
            callback = function()
                self:switchChapterRelative(1)
            end,
        }
        sub_items[#sub_items + 1] = {
            text = _("立即同步进度"),
            enabled_func = function()
                return self.active_session ~= nil
            end,
            callback = function()
                self:syncProgressManual()
            end,
        }
        sub_items[#sub_items + 1] = {
            text = _("刷新目录与手机断点"),
            enabled_func = function()
                return self.active_session ~= nil
            end,
            callback = function()
                self:refreshActiveCatalog()
            end,
        }
        sub_items[#sub_items + 1] = {
            text_func = function()
                local s = self.active_session
                if not s then
                    return _("缓存状态：未打开红笺书籍")
                end
                local cur = s.state.index or 0
                local total = #(s.state.chapters or {})
                local ahead = self.cache:cached_ahead_count(s.book_id, cur, self:getPrefetchCount(), total)
                return string.format("当前第 %d/%d 章 · 已预缓存后 %d 章", cur + 1, total, ahead)
            end,
            enabled = false,
            separator = true,
        }
    end

    sub_items[#sub_items + 1] = {
        text_func = function()
            local url = self:getServerURL()
            if url then
                return "服务器地址（" .. url .. "）"
            end
            return _("设置服务器地址…")
        end,
        callback = function()
            self:promptServerURL()
        end,
    }
    sub_items[#sub_items + 1] = {
        text_func = function()
            return string.format("预缓存后 %d 章（滑动窗口）", self:getPrefetchCount())
        end,
        callback = function()
            self:promptPrefetchCount()
        end,
    }
    sub_items[#sub_items + 1] = {
        text = _("自动双向同步阅读进度"),
        checked_func = function()
            return self:isAutoSyncEnabled()
        end,
        callback = function()
            local next_val = not self:isAutoSyncEnabled()
            self.settings:saveSetting("auto_sync", next_val)
            self.settings:flush()
        end,
    }
    sub_items[#sub_items + 1] = {
        text_func = function()
            if self.remote_plugin_version and self.remote_plugin_version ~= "" and self.remote_plugin_version ~= self.plugin_version then
                return string.format("从手机更新插件（v%s → v%s）", self.plugin_version, self.remote_plugin_version)
            end
            return string.format("从手机检查 / 更新插件（当前 v%s）", self.plugin_version)
        end,
        callback = function()
            self:checkAndUpdatePlugin()
        end,
    }
    sub_items[#sub_items + 1] = {
        text = _("清理红笺临时缓存"),
        callback = function()
            UIManager:show(ConfirmBox:new{
                text = _("确认清理本机所有红笺临时章节缓存？不影响手机上的书架与已同步进度。"),
                ok_text = _("清理"),
                ok_callback = function()
                    self.prefetch:cancel()
                    self.cache:clear_all()
                    self:showToast(_("已清理红笺临时缓存。"))
                end,
            })
        end,
    }

    menu_items.hjmy = {
        text = _("红笺墨语"),
        sorting_hint = "tools",
        sub_item_table = sub_items,
    }
end

function HJMY:promptServerURL(on_saved)
    local current = self.settings:readSetting("server_url") or "http://192.168.1.100:9876"
    local dialog
    dialog = InputDialog:new{
        title = _("红笺墨语局域网地址"),
        input = current,
        input_hint = "http://192.168.x.x:9876",
        description = _("填写红笺墨语 App「局域网阅读」页面显示的地址与端口。"),
        buttons = {
            {
                {
                    text = _("取消"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("保存并连接"),
                    is_enter_default = true,
                    callback = function()
                        local raw = dialog:getInputText()
                        local normalized = api.normalize_base_url(raw)
                        if not normalized then
                            self:showToast(_("地址格式无效，请输入如 http://192.168.1.5:9876。"))
                            return
                        end
                        self.settings:saveSetting("server_url", normalized)
                        self.settings:flush()
                        UIManager:close(dialog)
                        if on_saved then
                            on_saved(normalized)
                        else
                            self:showToast("已保存地址：" .. normalized)
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function HJMY:promptPrefetchCount()
    local spin = SpinWidget:new{
        title_text = _("滑动窗口预缓存章数"),
        info_text = _("打开章节后在后台自动缓存后续章节（手机锁屏长读可调大至 20–50 章），并自动清理窗口外的旧临时文件。"),
        value = self:getPrefetchCount(),
        value_min = 1,
        value_max = cache_mod.MAX_WINDOW_AFTER or 50,
        value_step = 1,
        default_value = cache_mod.DEFAULT_WINDOW_AFTER,
        callback = function(widget)
            local val = math.floor(tonumber(widget.value) or cache_mod.DEFAULT_WINDOW_AFTER)
            self.settings:saveSetting("prefetch_count", val)
            self.settings:flush()
            self:showToast(string.format("已设置为预缓存后 %d 章", val))
            if self.active_session then
                self:schedulePrefetch()
            end
        end,
    }
    UIManager:show(spin)
end

-- MARK: - Bookshelf & Book Opening

local function sort_books_recent_first(books)
    table.sort(books, function(a, b)
        local ta = tonumber(a.lastReadAt) or 0
        local tb = tonumber(b.lastReadAt) or 0
        if math.abs(ta - tb) > 0.001 then
            return ta > tb
        end
        return tostring(a.title or "") < tostring(b.title or "")
    end)
end

local function extract_text_books(session_data)
    local list = {}
    for _, b in ipairs((session_data and session_data.books) or {}) do
        if b.media == "text" then
            list[#list + 1] = b
        end
    end
    sort_books_recent_first(list)
    return list
end

function HJMY:openBookshelfFlow(initial_query)
    local base_url = self:getServerURL()
    if not base_url then
        self:promptServerURL(function()
            self:openBookshelfFlow(initial_query)
        end)
        return
    end
    NetworkMgr:runWhenOnline(function()
        self:resetSyncBackoff()
        local data, err = self:withLoadingNotice(_("正在连接红笺墨语书架…"), function()
            return api.fetch_session(base_url, initial_query, self:apiOpts(12))
        end)
        if err then
            self:showToast(err.message, 4)
            return
        end
        if type(data.pluginVersion) == "string" and data.pluginVersion ~= "" then
            self.remote_plugin_version = data.pluginVersion
        end
        local all_books = extract_text_books(data)
        local shelves = data.shelves or { { id = "primary", name = "默认书架" } }
        self:showBookshelfMenu(shelves, all_books, nil, initial_query, data.queryCanonical)
    end)
end

function HJMY:showBookshelfMenu(shelves, all_books, selected_shelf, query, query_canonical)
    selected_shelf = selected_shelf or self.settings:readSetting("active_shelf") or "all"
    local shelf_valid = (selected_shelf == "all")
    local shelf_name = "全部书架"
    for _, sh in ipairs(shelves) do
        if sh.id == selected_shelf then
            shelf_valid = true
            shelf_name = sh.name or sh.id
            break
        end
    end
    if not shelf_valid then
        selected_shelf = "all"
        shelf_name = "全部书架"
    end

    local has_query = type(query) == "string" and query ~= ""
    local normalized_q = has_query and query:lower():gsub("%s+", "") or nil
    local canonical_q = (type(query_canonical) == "string" and query_canonical ~= "") and query_canonical or nil
    local items = {}

    if #shelves > 1 then
        items[#items + 1] = {
            text = "切换书架分组（当前：" .. shelf_name .. "）",
            mandatory = tostring(#shelves) .. " 组",
            callback = function()
                self:showShelfPicker(shelves, all_books, query, canonical_q)
            end,
        }
    end

    items[#items + 1] = {
        text = has_query and ("搜索过滤：" .. query .. "（点此修改或清空）") or _("搜索书名或作者（支持繁简）…"),
        callback = function()
            local d
            d = InputDialog:new{
                title = _("搜索红笺书架"),
                input = query or "",
                buttons = {
                    {
                        {
                            text = _("清空"),
                            callback = function()
                                UIManager:close(d)
                                self:showBookshelfMenu(shelves, all_books, selected_shelf, nil, nil)
                            end,
                        },
                        {
                            text = _("搜索"),
                            is_enter_default = true,
                            callback = function()
                                local q = (d:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                                UIManager:close(d)
                                if q == "" then
                                    self:showBookshelfMenu(shelves, all_books, selected_shelf, nil, nil)
                                    return
                                end
                                local base_url = self:getServerURL()
                                if base_url then
                                    local data, err = self:withLoadingNotice(_("正在搜索红笺书架…"), function()
                                        return api.fetch_session(base_url, q, self:apiOpts(8))
                                    end)
                                    if not err and data then
                                        local fresh_books = extract_text_books(data)
                                        local fresh_shelves = data.shelves or shelves
                                        self:showBookshelfMenu(fresh_shelves, fresh_books, selected_shelf, q, data.queryCanonical)
                                        return
                                    end
                                end
                                self:showBookshelfMenu(shelves, all_books, selected_shelf, q, nil)
                            end,
                        },
                    },
                },
            }
            UIManager:show(d)
            d:onShowKeyboard()
        end,
    }

    local matched = 0
    for _, book in ipairs(all_books) do
        local shelf_ok = (selected_shelf == "all") or ((book.shelf or "primary") == selected_shelf)
        local query_ok = true
        if has_query then
            if canonical_q and type(book.searchKey) == "string" and book.searchKey ~= "" then
                query_ok = (book.searchKey:find(canonical_q, 1, true) ~= nil)
            else
                local t = (book.title or ""):lower():gsub("%s+", "")
                local a = (book.author or ""):lower():gsub("%s+", "")
                local sk = (book.searchKey or ""):lower()
                query_ok = (t:find(normalized_q, 1, true) ~= nil)
                    or (a:find(normalized_q, 1, true) ~= nil)
                    or (sk ~= "" and sk:find(normalized_q, 1, true) ~= nil)
            end
        end
        if shelf_ok and query_ok then
            matched = matched + 1
            local pct = math.floor(math.max(0, math.min(1, tonumber(book.progress) or 0)) * 100 + 0.5)
            local kind_tag = (book.kind == "local") and "本地" or "在线"
            local author_part = (book.author and book.author ~= "") and (" · " .. book.author) or ""
            local chap_part = (book.chapterTitle and book.chapterTitle ~= "") and (" | " .. book.chapterTitle) or ""
            items[#items + 1] = {
                text = (book.title or "未命名") .. author_part .. chap_part,
                mandatory = string.format("%s %d%%", kind_tag, pct),
                book = book,
                callback = function()
                    self:openBookFromRemote(book)
                end,
            }
        end
    end

    if matched == 0 then
        items[#items + 1] = {
            text = _("当前筛选下暂无可同步阅读的文字书籍"),
            enabled = false,
        }
    end

    if self.shelf_menu then
        UIManager:close(self.shelf_menu)
        self.shelf_menu = nil
    end

    local menu = Menu:new{
        title = string.format("红笺墨语 · %s（%d 本）", shelf_name, matched),
        item_table = items,
        is_borderless = true,
        is_popout = false,
        single_line = false,
        multilines_show_more_text = true,
        onMenuChoice = function(_, item)
            if item and item.callback then
                item.callback()
            end
        end,
        close_callback = function()
            if self.shelf_menu then
                UIManager:close(self.shelf_menu)
                self.shelf_menu = nil
            end
        end,
    }
    self.shelf_menu = menu
    UIManager:show(menu)
end

function HJMY:showShelfPicker(shelves, all_books, query, query_canonical)
    local picker_items = {
        {
            text = _("全部书架"),
            callback = function()
                self.settings:saveSetting("active_shelf", "all")
                self.settings:flush()
                self:showBookshelfMenu(shelves, all_books, "all", query, query_canonical)
            end,
        },
    }
    for _, sh in ipairs(shelves) do
        picker_items[#picker_items + 1] = {
            text = sh.name or sh.id,
            callback = function()
                self.settings:saveSetting("active_shelf", sh.id)
                self.settings:flush()
                self:showBookshelfMenu(shelves, all_books, sh.id, query, query_canonical)
            end,
        }
    end
    local picker
    picker = Menu:new{
        title = _("选择红笺书架分组"),
        item_table = picker_items,
        is_borderless = true,
        is_popout = false,
        onMenuChoice = function(_, item)
            UIManager:close(picker)
            if item and item.callback then
                item.callback()
            end
        end,
        close_callback = function()
            UIManager:close(picker)
        end,
    }
    UIManager:show(picker)
end

function HJMY:resumeLastBook()
    local last_id = self.settings:readSetting("last_book_id")
    if not last_id or last_id == "" then
        self:showToast(_("还没有通过红笺墨语打开过书籍。"))
        return
    end
    local local_state = self.cache:read_state(last_id)
    local base_url = self:getServerURL()
    if base_url then
        NetworkMgr:runWhenOnline(function()
            self:openBookFromRemote({
                id = last_id,
                title = (local_state and local_state.title) or "红笺书籍",
                author = (local_state and local_state.author) or "",
            })
        end)
    elseif local_state then
        self:openBookOfflineFallback(last_id, local_state)
    else
        self:promptServerURL()
    end
end

function HJMY:openBookOfflineFallback(book_id, state)
    local idx = math.floor(tonumber(state.index) or 0)
    local ch = self.cache:read_chapter(book_id, idx)
    if not ch then
        self:showToast(_("当前离线且本章未缓存，请连接手机局域网后再试。"), 4)
        return
    end
    self:renderAndOpenChapter(book_id, state, ch, "offset", tonumber(state.offset) or 0, false)
end

function HJMY:openBookFromRemote(book, force_refresh)
    local base_url = self:getServerURL()
    if not base_url then
        self:promptServerURL()
        return
    end

    local book_id = book.id
    local existing_state = self.cache:read_state(book_id)
    self:resetSyncBackoff()
    local cat, err = self:withLoadingNotice(
        string.format("正在打开《%s》…", tostring(book.title or "红笺书籍")),
        function()
            return api.fetch_catalog(base_url, book_id, force_refresh == true, self:apiOpts(20))
        end
    )
    if err then
        if err.network and existing_state then
            self:showToast(_("未连上手机，尝试打开本地缓存章节…"), 2)
            self:openBookOfflineFallback(book_id, existing_state)
            return
        end
        self:showToast(err.message, 4)
        return
    end

    local chapters = cat.chapters or {}
    if #chapters == 0 then
        self:showToast(_("这本书暂无可阅读章节。"), 3)
        return
    end

    local resume = cat.resume or {}
    local remote_index = math.max(0, math.min(#chapters - 1, math.floor(tonumber(resume.index) or 0)))
    local remote_offset = math.max(0, math.floor(tonumber(resume.offset) or 0))
    local remote_fraction = math.max(0, math.min(1, tonumber(resume.fraction) or 0))
    local remote_rev = tostring(cat.progressRevision or "")

    local new_state = {
        book_id = book_id,
        title = tostring(cat.title or book.title or "未命名"),
        author = tostring(cat.author or book.author or ""),
        kind = tostring(cat.kind or book.kind or "online"),
        chapters = chapters,
        index = remote_index,
        offset = remote_offset,
        base_revision = remote_rev,
        writable = cat.writable ~= false,
        pending_sync = false,
        updated_at = os.time(),
    }

    local has_unsynced_local = existing_state
        and existing_state.pending_sync == true
        and (existing_state.index ~= remote_index or math.abs((existing_state.offset or 0) - remote_offset) > 80)

    if has_unsynced_local then
        local local_idx = math.max(0, math.min(#chapters - 1, math.floor(tonumber(existing_state.index) or 0)))
        local local_title = chapters[local_idx + 1] or ("第 " .. tostring(local_idx + 1) .. " 章")
        local remote_title = chapters[remote_index + 1] or ("第 " .. tostring(remote_index + 1) .. " 章")
        UIManager:show(ConfirmBox:new{
            text = string.format(
                "检测到未同步进度：\n• 手机最新：%s\n• 本机上次：%s\n\n是否跳转到手机最新进度？",
                remote_title,
                local_title
            ),
            ok_text = _("用手机进度"),
            cancel_text = _("保留本机并同步"),
            ok_callback = function()
                self:fetchAndOpenChapter(book_id, new_state, remote_index, "offset", remote_offset, false, {
                    fraction = remote_fraction,
                })
            end,
            cancel_callback = function()
                new_state.index = local_idx
                new_state.offset = math.max(0, math.floor(tonumber(existing_state.offset) or 0))
                new_state.pending_sync = true
                self:fetchAndOpenChapter(book_id, new_state, local_idx, "offset", new_state.offset, true)
            end,
        })
        return
    end

    self:fetchAndOpenChapter(book_id, new_state, remote_index, "offset", remote_offset, false, {
        fraction = remote_fraction,
    })
end

function HJMY:withLoadingNotice(text, fn)
    local notice = InfoMessage:new{ text = text }
    UIManager:show(notice)
    if UIManager.forceRePaint then
        pcall(UIManager.forceRePaint, UIManager)
    end
    local ok, res, err = pcall(fn)
    UIManager:close(notice)
    if not ok then
        return nil, { status = 0, code = "internal", message = tostring(res), network = false }
    end
    return res, err
end

-- MARK: - Source Switching (Kindle -> Phone SwitchBookSourceUseCase & CommitPreparedSourceSwitchUseCase)

function HJMY:showSourceSwitchFlow(force_refresh)
    local s = self.active_session
    if not s then
        return
    end
    if s.state.kind ~= "online" then
        self:showToast(_("仅在线书籍支持切换书源。"))
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        self:promptServerURL()
        return
    end

    NetworkMgr:runWhenOnline(function()
        local prompt = force_refresh and _("正在重新搜索可用书源，请稍候…") or _("正在通过手机搜索可用书源，请稍候…")
        local data, err = self:withLoadingNotice(prompt, function()
            return api.fetch_source_candidates(base_url, s.book_id, force_refresh == true, self:apiOpts(90))
        end)

        if err then
            self:showToast(err.message, 4)
            return
        end

        local list = data.candidates or {}
        local current_source = tostring(data.currentSource or "")
        local blocked_count = math.floor(tonumber(data.blockedCount) or 0)

        local items = {
            {
                text = _("重新搜索候选书源"),
                mandatory = "刷新",
                callback = function()
                    self:showSourceSwitchFlow(true)
                end,
            },
        }
        if current_source ~= "" then
            items[#items + 1] = {
                text = "当前书源：" .. current_source,
                enabled = false,
            }
        end
        if blocked_count > 0 then
            items[#items + 1] = {
                text = string.format("另有 %d 个书源需在手机端登录或验证后可用", blocked_count),
                enabled = false,
            }
        end

        if #list == 0 then
            items[#items + 1] = {
                text = _("暂未搜到其他可用书源，可尝试刷新或检查手机书源"),
                enabled = false,
            }
        else
            for _, cand in ipairs(list) do
                local name = tostring(cand.sourceName or "未命名书源")
                local last_ch = (type(cand.lastChapterTitle) == "string" and cand.lastChapterTitle ~= "")
                    and (" · " .. cand.lastChapterTitle) or ""
                local match_label = tostring(cand.matchLabel or "")
                local ms = tonumber(cand.respondTimeMs)
                local right_label = match_label
                if ms and ms > 0 then
                    right_label = (right_label ~= "" and (right_label .. " ") or "") .. string.format("%dms", math.floor(ms))
                end
                items[#items + 1] = {
                    text = name .. last_ch,
                    mandatory = right_label,
                    candidate = cand,
                    callback = function()
                        self:executeSourceSwitch(cand, false)
                    end,
                }
            end
        end

        if self.source_menu then
            UIManager:close(self.source_menu)
            self.source_menu = nil
        end

        local menu = Menu:new{
            title = string.format("切换书源 · %s（%d 个候选）", s.state.title or "在线书", #list),
            item_table = items,
            is_borderless = true,
            is_popout = false,
            single_line = false,
            multilines_show_more_text = true,
            onMenuChoice = function(_, item)
                if item and item.callback then
                    if self.source_menu then
                        UIManager:close(self.source_menu)
                        self.source_menu = nil
                    end
                    local cb = item.callback
                    UIManager:nextTick(function()
                        cb()
                    end)
                end
            end,
            close_callback = function()
                if self.source_menu then
                    UIManager:close(self.source_menu)
                    self.source_menu = nil
                end
            end,
        }
        self.source_menu = menu
        UIManager:show(menu)
    end)
end

function HJMY:executeSourceSwitch(candidate, overwrite)
    local s = self.active_session
    if not s or s.switching then
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        self:promptServerURL()
        return
    end

    self:resetSyncBackoff()
    local current_offset = self:readCurrentUTF16Offset()
    s.state.offset = current_offset
    local total_utf16 = (s.indexed and tonumber(s.indexed.total_utf16)) or 0
    local chapter_fraction = (total_utf16 > 0) and math.max(0, math.min(1, current_offset / total_utf16)) or 0

    local source_name = tostring(candidate.sourceName or "目标书源")
    local res, err = self:withLoadingNotice(
        string.format("正在切换到「%s」并校验正文，请稍候…", source_name),
        function()
            return api.switch_source(base_url, {
                book_id = s.book_id,
                candidate_id = candidate.candidateId,
                chapter_index = s.state.index or 0,
                chapter_fraction = chapter_fraction,
                overwrite = overwrite == true,
            }, self:apiOpts(95))
        end
    )

    if err then
        if err.status == 409 and err.code == "source_conflict" then
            local p = err.payload or {}
            local target_name = tostring(p.targetSourceName or source_name)
            local existing_ch = (type(p.existingChapterTitle) == "string" and p.existingChapterTitle ~= "")
                and ("\n• 已有进度：" .. p.existingChapterTitle) or ""
            UIManager:show(ConfirmBox:new{
                text = string.format(
                    "目标书源「%s」在手机书架中已存在记录。%s\n\n是否覆盖手机端原有记录并切换到该书源？",
                    target_name,
                    existing_ch
                ),
                ok_text = _("覆盖并切换"),
                cancel_text = _("取消"),
                ok_callback = function()
                    self:executeSourceSwitch(candidate, true)
                end,
            })
            return
        end
        self:showToast(err.message, 4.5)
        return
    end

    local new_book_id = tostring(res.bookId or "")
    local chapters = res.chapters or {}
    if new_book_id == "" or #chapters == 0 then
        self:showToast(_("换源成功但返回目录为空，请重新打开书架。"), 4)
        return
    end

    local old_book_id = s.book_id
    s.switching = true
    self:cancelTimers()
    self.prefetch:cancel()

    -- Flush current typography settings before copying .sdr; old files/sdr are cleaned after switchDocument closes old book.
    local cleanup_old_id = nil
    if old_book_id ~= new_book_id then
        if self.ui and self.ui.doc_settings and self.ui.doc_settings.flush then
            pcall(self.ui.doc_settings.flush, self.ui.doc_settings)
        end
        self.cache:migrate_book_sdr(old_book_id, new_book_id)
        cleanup_old_id = old_book_id
    else
        self.cache:prune_window(new_book_id, -999, 0, 0)
    end

    local resume = res.resume or {}
    local mapped_index = math.max(0, math.min(#chapters - 1, math.floor(tonumber(resume.index) or 0)))
    local mapped_offset = math.max(0, math.floor(tonumber(resume.offset) or 0))
    local new_rev = tostring(res.progressRevision or "")
    local final_source_name = tostring(res.sourceName or source_name)

    if type(res.chapter) == "table" and type(res.chapter.text) == "string" then
        self.cache:write_chapter(new_book_id, mapped_index, res.chapter)
    end

    local new_state = {
        book_id = new_book_id,
        title = tostring(res.title or s.state.title or "未命名"),
        author = tostring(res.author or s.state.author or ""),
        kind = "online",
        source_name = final_source_name,
        chapters = chapters,
        index = mapped_index,
        offset = mapped_offset,
        base_revision = new_rev,
        writable = res.writable ~= false,
        pending_sync = false,
        updated_at = os.time(),
    }

    local toast_after = res.isFallbackToFirstChapter
        and string.format("已切换至「%s」（未匹配原章节，已跳至第一章）", final_source_name)
        or string.format("已切换至「%s」", final_source_name)

    local ok = self:fetchAndOpenChapter(new_book_id, new_state, mapped_index, "offset", mapped_offset, false, {
        fraction = math.max(0, math.min(1, tonumber(resume.fraction) or 0)),
        toast_after_open = toast_after,
        cleanup_old_book_id = cleanup_old_id,
    })
    if not ok and self.active_session == s then
        s.switching = false
    end
end

function HJMY:fetchAndOpenChapter(book_id, state, target_index, open_mode, target_offset, sync_on_open, open_extras)
    local base_url = self:getServerURL()
    local ch = self.cache:read_chapter(book_id, target_index)
    if not ch then
        if not base_url then
            self:showToast(_("未配置红笺墨语服务器地址。"), 3)
            return false
        end
        local chapter_label = (state.chapters and state.chapters[target_index + 1])
            or string.format("第 %d 章", target_index + 1)
        local fetched, err = self:withLoadingNotice(
            string.format("正在加载：%s…", tostring(chapter_label)),
            function()
                return api.fetch_chapter(base_url, book_id, target_index, self:apiOpts(25))
            end
        )
        if err then
            self:showToast(err.message, 4)
            return false
        end
        self:resetSyncBackoff()
        self.cache:write_chapter(book_id, target_index, fetched)
        ch = self.cache:read_chapter(book_id, target_index) or fetched
        if fetched.progressRevision and (not state.base_revision or state.base_revision == "") then
            state.base_revision = tostring(fetched.progressRevision)
        end
    end

    state.index = target_index
    state.content_revision = tostring(ch.revision or "")
    if open_mode == "offset" then
        state.offset = math.max(0, math.floor(tonumber(target_offset) or 0))
    elseif open_mode == "start" then
        state.offset = 0
    elseif open_mode == "end" then
        state.offset = xhtml_mod.utf16_length(ch.text or "")
    end
    state.updated_at = os.time()

    self.cache:prune_window(book_id, target_index, self:getPrefetchCount(), cache_mod.DEFAULT_WINDOW_BEFORE)
    self.cache:write_state(book_id, state)

    self.settings:saveSetting("last_book_id", book_id)
    self.settings:flush()

    if self.shelf_menu then
        UIManager:close(self.shelf_menu)
        self.shelf_menu = nil
    end

    self:renderAndOpenChapter(book_id, state, ch, open_mode, target_offset, sync_on_open, open_extras)
    return true
end

function HJMY:buildChapterXHTMLWithCacheBust(book_id, state, ch)
    local path = self.cache:book_xhtml_path(book_id)
    local prev_size = lfs.attributes(path, "size") or 0
    local html = xhtml_mod.build_xhtml({
        book_title = state.title,
        author = state.author,
        chapter_title = ch.title or (state.chapters and state.chapters[(state.index or 0) + 1]) or "未命名章节",
        chapter_index = state.index or 0,
        total_chapters = #(state.chapters or {}),
        revision = ch.revision or "",
        text = ch.text or "",
        stamp = os.time(),
    })
    -- Ensure file size differs from prior chapter so CREngine cr3cache never serves a stale DOM.
    if #html == prev_size then
        html = html .. " \n"
    end
    return html
end

function HJMY:renderAndOpenChapter(book_id, state, ch, open_mode, target_offset, sync_on_open, open_extras)
    local xhtml = self:buildChapterXHTMLWithCacheBust(book_id, state, ch)
    local target_path = self.cache:book_xhtml_path(book_id)
    open_extras = open_extras or {}

    PENDING_OPEN[book_id] = {
        mode = open_mode or "offset",
        offset = tonumber(target_offset) or 0,
        fraction = tonumber(open_extras.fraction) or 0,
        sync_on_open = sync_on_open == true,
        toast_after_open = open_extras.toast_after_open,
        cleanup_old_book_id = open_extras.cleanup_old_book_id,
    }

    local is_reloading_same_book = self.ui
        and self.ui.document
        and self.ui.reloadDocument
        and self.cache:book_id_for_path(self.ui.document.file) == book_id

    if is_reloading_same_book then
        if self.active_session then
            self.active_session.switching = true
        end
        self:cancelTimers()
        self.prefetch:cancel()
        self.ui:reloadDocument(function(file)
            self.cache:write_book_xhtml(book_id, xhtml)
            self.cache:write_state(book_id, state)
        end, true)
    else
        local ok_write, werr = self.cache:write_book_xhtml(book_id, xhtml)
        if not ok_write then
            PENDING_OPEN[book_id] = nil
            self:showToast("写入临时章节文件失败：" .. tostring(werr), 4)
            return
        end
        self.cache:write_state(book_id, state)
        if self.ui and self.ui.switchDocument and self.ui.document then
            self.ui:switchDocument(target_path, true)
        else
            local ReaderUI = require("apps/reader/readerui")
            ReaderUI:showReader(target_path, nil, true)
        end
    end
end

-- MARK: - Reader Lifecycle & Seamless Chapter Switching

function HJMY:onReaderReady()
    if not self.ui or not self.ui.document or not self.ui.document.file then
        return
    end
    local book_id = self.cache:book_id_for_path(self.ui.document.file)
    if not book_id then
        self.active_session = nil
        return
    end

    local state = self.cache:read_state(book_id)
    if not state then
        return
    end
    local idx = math.floor(tonumber(state.index) or 0)
    local ch = self.cache:read_chapter(book_id, idx)
    if not ch then
        return
    end

    local indexed = xhtml_mod.index_paragraphs(ch.text or "")
    self.active_session = {
        book_id = book_id,
        state = state,
        chapter = ch,
        indexed = indexed,
        switching = false,
        syncing = false,
        conflict_open = false,
        suppress_updates = true,
    }

    self:installReaderHooks()

    local pending = PENDING_OPEN[book_id]
    PENDING_OPEN[book_id] = nil

    -- Apply target position on nextTick so it runs after CREngine initial layout & shared `.sdr` last_xpointer restore.
    UIManager:nextTick(function()
        local s = self.active_session
        if not s or s.book_id ~= book_id then
            return
        end
        if pending then
            self:applyPendingPosition(pending)
        end
        local current_offset = self:readCurrentUTF16Offset()
        -- Preserve target offset if page jump was just dispatched and CREngine has not settled yet.
        if pending and pending.mode == "offset" and current_offset == 0 then
            local fallback_offset = math.floor(tonumber(pending.offset) or 0)
            if fallback_offset <= 0 and (tonumber(pending.fraction) or 0) > 0 then
                fallback_offset = xhtml_mod.fraction_to_utf16(s.indexed, s.chapter.text or "", pending.fraction)
            end
            if fallback_offset > 0 then
                current_offset = fallback_offset
            end
        end
        s.state.offset = current_offset
        self.cache:write_state(book_id, s.state)

        -- Release suppress_updates on the next tick so asynchronous PosUpdate from GotoXPointer
        -- does not masquerade as a user page turn and push page-top offset back to the phone.
        UIManager:nextTick(function()
            if self.active_session == s then
                s.suppress_updates = false
            end
        end)

        if pending and type(pending.cleanup_old_book_id) == "string" and pending.cleanup_old_book_id ~= "" and pending.cleanup_old_book_id ~= book_id then
            self.cache:remove_book_cache(pending.cleanup_old_book_id, true)
        end

        if pending and type(pending.toast_after_open) == "string" and pending.toast_after_open ~= "" then
            self:showToast(pending.toast_after_open, 3)
        end

        if pending and pending.sync_on_open and self:isAutoSyncEnabled() then
            s.state.pending_sync = true
            self:scheduleDebouncedSync(0.6)
        elseif not pending and self:isAutoSyncEnabled() then
            -- Re-opened from KOReader History/Home screen: check phone for newer progress.
            self:scheduleRemoteProgressCheck()
        end
        self:schedulePrefetch()
    end)
end

function HJMY:applyPendingPosition(pending)
    local s = self.active_session
    if not s or not self.ui or not self.ui.document then
        return
    end
    local doc = self.ui.document
    local mode = pending.mode or "start"
    local total_pages = (doc.getPageCount and doc:getPageCount()) or 1

    if mode == "start" then
        self.ui:handleEvent(Event:new("GotoPage", 1))
        return
    end

    if mode == "end" then
        self.ui:handleEvent(Event:new("GotoPage", math.max(1, total_pages)))
        return
    end

    local offset = math.floor(tonumber(pending.offset) or 0)
    local pending_fraction = math.max(0, math.min(1, tonumber(pending.fraction) or 0))
    if offset <= 0 and pending_fraction > 0 then
        offset = xhtml_mod.fraction_to_utf16(s.indexed, s.chapter.text or "", pending_fraction)
    end
    if offset <= 0 then
        self.ui:handleEvent(Event:new("GotoPage", 1))
        return
    end

    local loc = xhtml_mod.locate_utf16(s.indexed, offset)
    local target_fraction = loc.fraction > 0 and loc.fraction or pending_fraction
    local sample_xp = (self.ui.rolling and self.ui.rolling.current_xp)
        or (doc.getXPointer and doc:getXPointer())
        or "/html/body"

    local candidate_xps = {
        xhtml_mod.build_target_xpointer(sample_xp, loc.paragraph_index, loc.cp_offset, true),
        xhtml_mod.build_target_xpointer(sample_xp, loc.paragraph_index, loc.cp_offset, false),
        xhtml_mod.build_target_xpointer(sample_xp, loc.paragraph_index, 0, false),
    }

    local expects_past_first_page = total_pages > 1 and target_fraction >= (1 / total_pages) * 0.85
    local jumped = false
    for _, xp in ipairs(candidate_xps) do
        local resolved_page = nil
        if doc.getPageFromXPointer then
            local ok_p, p = pcall(doc.getPageFromXPointer, doc, xp)
            if ok_p and type(p) == "number" and p >= 1 then
                resolved_page = p
            end
        end
        -- CREngine often returns page 1 when an XPointer misses; reject false-positive page 1 for mid/late chapter offsets.
        if resolved_page and (not expects_past_first_page or resolved_page > 1) then
            self.ui:handleEvent(Event:new("GotoXPointer", xp))
            local actual_page = (doc.getCurrentPage and doc:getCurrentPage()) or resolved_page
            if not expects_past_first_page or actual_page > 1 then
                jumped = true
                break
            end
            if resolved_page > 1 then
                self.ui:handleEvent(Event:new("GotoPage", resolved_page))
                jumped = true
                break
            end
        end
    end

    if not jumped then
        self.ui:handleEvent(Event:new("GotoPercent", target_fraction * 100))
        local actual_page = (doc.getCurrentPage and doc:getCurrentPage()) or 1
        if expects_past_first_page and actual_page <= 1 then
            local approx_page = math.max(2, math.min(total_pages, math.floor(target_fraction * total_pages) + 1))
            self.ui:handleEvent(Event:new("GotoPage", approx_page))
        end
    end

    if UIManager.setDirty then
        pcall(UIManager.setDirty, UIManager, self.ui, "partial")
    end
end

function HJMY:installReaderHooks()
    if self.hooks_installed or not self.ui then
        return
    end
    self.hooks_installed = true

    local plugin = self

    -- Hook ReaderRolling:onGotoViewRel on this ReaderUI instance only.
    if self.ui.rolling and type(self.ui.rolling.onGotoViewRel) == "function" then
        self.orig_rolling_goto_rel = self.ui.rolling.onGotoViewRel
        self.ui.rolling.onGotoViewRel = function(rolling, diff, ...)
            if plugin:interceptBoundaryTurn(diff) then
                return true
            end
            return plugin.orig_rolling_goto_rel(rolling, diff, ...)
        end
    end

    if self.ui.paging and type(self.ui.paging.onGotoViewRel) == "function" then
        self.orig_paging_goto_rel = self.ui.paging.onGotoViewRel
        self.ui.paging.onGotoViewRel = function(paging, diff, ...)
            if plugin:interceptBoundaryTurn(diff) then
                return true
            end
            return plugin.orig_paging_goto_rel(paging, diff, ...)
        end
    end

    -- Hook EndOfBook on this ReaderUI instance only so chapter transitions never pop the finish dialog.
    if type(self.ui.onEndOfBook) == "function" then
        self.orig_ui_end_of_book = self.ui.onEndOfBook
        self.ui.onEndOfBook = function(ui_inst, ...)
            local s = plugin.active_session
            if s and not s.switching then
                local total = #(s.state.chapters or {})
                if (s.state.index or 0) + 1 < total then
                    plugin:switchChapterRelative(1)
                    return true
                end
            end
            return plugin.orig_ui_end_of_book(ui_inst, ...)
        end
    end
end

function HJMY:uninstallReaderHooks()
    if not self.hooks_installed or not self.ui then
        return
    end
    if self.ui.rolling and self.orig_rolling_goto_rel then
        self.ui.rolling.onGotoViewRel = self.orig_rolling_goto_rel
        self.orig_rolling_goto_rel = nil
    end
    if self.ui.paging and self.orig_paging_goto_rel then
        self.ui.paging.onGotoViewRel = self.orig_paging_goto_rel
        self.orig_paging_goto_rel = nil
    end
    if self.orig_ui_end_of_book then
        self.ui.onEndOfBook = self.orig_ui_end_of_book
        self.orig_ui_end_of_book = nil
    end
    self.hooks_installed = false
end

function HJMY:interceptBoundaryTurn(diff)
    local s = self.active_session
    if not s or not self.ui or not self.ui.document then
        return false
    end
    local delta = tonumber(diff) or 0
    if delta == 0 then
        return false
    end
    if s.switching then
        return true
    end

    local doc = self.ui.document
    local current_page = (doc.getCurrentPage and doc:getCurrentPage()) or 1
    local page_count = (doc.getPageCount and doc:getPageCount()) or 1

    if delta > 0 and current_page >= page_count then
        local total = #(s.state.chapters or {})
        if (s.state.index or 0) + 1 < total then
            self:switchChapterRelative(1)
            return true
        end
        -- Final chapter of the whole book: flush final progress in background and let KOReader handle EndOfBook.
        self:flushProgressSync(true)
        return false
    end

    if delta < 0 and current_page <= 1 then
        if (s.state.index or 0) > 0 then
            self:switchChapterRelative(-1)
            return true
        end
        self:showToast(_("已经是第一章。"), 1.5)
        return true
    end

    return false
end

function HJMY:switchChapterRelative(delta)
    local s = self.active_session
    if not s or s.switching then
        return
    end
    local chapters = s.state.chapters or {}
    local target = (s.state.index or 0) + delta
    if target < 0 then
        self:showToast(_("已经是第一章。"), 1.5)
        return
    end
    if target >= #chapters then
        self:showToast(_("已经是最后一章。"), 1.5)
        return
    end

    s.switching = true
    local open_mode = (delta < 0) and "end" or "start"
    local ok = self:fetchAndOpenChapter(s.book_id, s.state, target, open_mode, 0, true)
    if not ok and self.active_session == s then
        s.switching = false
    end
end

function HJMY:showCatalogMenu(filter_query)
    local s = self.active_session
    if not s then
        return
    end
    local chapters = s.state.chapters or {}
    local total_count = #chapters
    local current_idx = s.state.index or 0
    local has_filter = type(filter_query) == "string" and filter_query ~= ""
    local normalized_filter = has_filter and filter_query:lower():gsub("%s+", "") or nil

    local items = {}
    local menu

    if total_count > 1 then
        items[#items + 1] = {
            text = string.format("输入章号跳转（1 – %d）…", total_count),
            mandatory = string.format("当前 %d", current_idx + 1),
            action = "jump",
        }
    end
    items[#items + 1] = {
        text = has_filter and ("章节筛选：" .. filter_query .. "（点此修改或清空）") or _("搜索章节标题…"),
        action = "filter",
    }

    local header_rows = #items
    local matched_count = 0
    for i, title in ipairs(chapters) do
        local idx0 = i - 1
        local match_ok = true
        if normalized_filter then
            local norm_title = tostring(title or ""):lower():gsub("%s+", "")
            match_ok = (norm_title:find(normalized_filter, 1, true) ~= nil) or (tostring(i) == normalized_filter)
        end
        if match_ok then
            matched_count = matched_count + 1
            local cached_mark = self.cache:has_chapter(s.book_id, idx0) and "已缓" or ""
            local cur_mark = (idx0 == current_idx) and "▶ " or ""
            items[#items + 1] = {
                text = string.format("%s%d. %s", cur_mark, i, title),
                mandatory = cached_mark,
                chapter_index = idx0,
            }
        end
    end

    if matched_count == 0 then
        items[#items + 1] = {
            text = _("未找到匹配的章节"),
            enabled = false,
        }
    end

    local title_str = has_filter
        and string.format("%s · 筛选 %d/%d 章", s.state.title or "红笺书籍", matched_count, total_count)
        or string.format("%s · 目录（共 %d 章）", s.state.title or "红笺书籍", total_count)

    menu = Menu:new{
        title = title_str,
        item_table = items,
        is_borderless = true,
        is_popout = false,
        onMenuChoice = function(_, item)
            if not item then return end
            if item.action == "jump" then
                self:promptCatalogJumpDialog(menu, s, total_count, header_rows, has_filter)
                return
            elseif item.action == "filter" then
                self:promptCatalogFilterDialog(menu, filter_query)
                return
            end
            UIManager:close(menu)
            if item.chapter_index ~= nil and self.active_session == s then
                if item.chapter_index == s.state.index then
                    return
                end
                s.switching = true
                local ok = self:fetchAndOpenChapter(s.book_id, s.state, item.chapter_index, "start", 0, true)
                if not ok and self.active_session == s then
                    s.switching = false
                end
            end
        end,
        close_callback = function()
            UIManager:close(menu)
        end,
    }
    -- Open directly on the page containing the current chapter when unfiltered.
    if not has_filter and menu.perpage and menu.perpage > 0 then
        local target_row = header_rows + current_idx + 1
        local target_page = math.floor((target_row - 1) / menu.perpage) + 1
        if menu.onGotoPage then
            pcall(menu.onGotoPage, menu, target_page)
        end
    end
    UIManager:show(menu)
end

function HJMY:promptCatalogJumpDialog(catalog_menu, session_ref, total_count, header_rows, has_filter)
    local d
    d = InputDialog:new{
        title = string.format("跳转到指定章节（1 – %d）", total_count),
        input = tostring((session_ref.state.index or 0) + 1),
        input_type = "number",
        buttons = {
            {
                {
                    text = _("取消"),
                    id = "close",
                    callback = function()
                        UIManager:close(d)
                    end,
                },
                {
                    text = _("定位目录页"),
                    callback = function()
                        local n = math.floor(tonumber(d:getInputText()) or 0)
                        if n < 1 or n > total_count then
                            self:showToast(string.format("请输入 1 到 %d 之间的章号。", total_count), 2.5)
                            return
                        end
                        UIManager:close(d)
                        if has_filter then
                            UIManager:close(catalog_menu)
                            self:showCatalogMenu(nil)
                            return
                        end
                        if catalog_menu.perpage and catalog_menu.perpage > 0 and catalog_menu.onGotoPage then
                            local target_row = header_rows + n
                            local target_page = math.floor((target_row - 1) / catalog_menu.perpage) + 1
                            pcall(catalog_menu.onGotoPage, catalog_menu, target_page)
                        end
                    end,
                },
                {
                    text = _("直接打开"),
                    is_enter_default = true,
                    callback = function()
                        local n = math.floor(tonumber(d:getInputText()) or 0)
                        if n < 1 or n > total_count then
                            self:showToast(string.format("请输入 1 到 %d 之间的章号。", total_count), 2.5)
                            return
                        end
                        UIManager:close(d)
                        UIManager:close(catalog_menu)
                        if self.active_session == session_ref then
                            local idx0 = n - 1
                            if idx0 == session_ref.state.index then
                                return
                            end
                            session_ref.switching = true
                            local ok = self:fetchAndOpenChapter(session_ref.book_id, session_ref.state, idx0, "start", 0, true)
                            if not ok and self.active_session == session_ref then
                                session_ref.switching = false
                            end
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(d)
    d:onShowKeyboard()
end

function HJMY:promptCatalogFilterDialog(catalog_menu, current_query)
    local d
    d = InputDialog:new{
        title = _("搜索章节标题"),
        input = current_query or "",
        buttons = {
            {
                {
                    text = _("清空"),
                    callback = function()
                        UIManager:close(d)
                        UIManager:close(catalog_menu)
                        self:showCatalogMenu(nil)
                    end,
                },
                {
                    text = _("筛选"),
                    is_enter_default = true,
                    callback = function()
                        local q = (d:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                        UIManager:close(d)
                        UIManager:close(catalog_menu)
                        self:showCatalogMenu(q ~= "" and q or nil)
                    end,
                },
            },
        },
    }
    UIManager:show(d)
    d:onShowKeyboard()
end

function HJMY:refreshActiveCatalog()
    local s = self.active_session
    if not s then
        return
    end
    NetworkMgr:runWhenOnline(function()
        self:openBookFromRemote({
            id = s.book_id,
            title = s.state.title,
            author = s.state.author,
            kind = s.state.kind,
        }, true)
    end)
end

-- MARK: - Sliding-Window Background Prefetch

function HJMY:schedulePrefetch()
    local s = self.active_session
    if not s then
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        return
    end
    if self.prefetch_timer then
        UIManager:unschedule(self.prefetch_timer)
        self.prefetch_timer = nil
    end

    local book_id = s.book_id
    local cur_index = s.state.index or 0
    local total = #(s.state.chapters or {})
    local prefetch_count = self:getPrefetchCount()

    self.prefetch_timer = function()
        self.prefetch_timer = nil
        if not self.active_session or self.active_session.book_id ~= book_id then
            return
        end
        if NetworkMgr.isConnected and not NetworkMgr:isConnected() then
            return
        end
        self.cache:prune_window(book_id, cur_index, prefetch_count, cache_mod.DEFAULT_WINDOW_BEFORE)
        self.prefetch:start({
            cache = self.cache,
            book_id = book_id,
            current_index = cur_index,
            total_chapters = total,
            count = prefetch_count,
            base_url = base_url,
            user_agent = self.user_agent,
        })
    end
    UIManager:scheduleIn(0.45, self.prefetch_timer)
end

-- MARK: - Bidirectional Reading Progress Sync

function HJMY:readCurrentUTF16Offset(hint_page)
    local s = self.active_session
    if not s or not self.ui or not self.ui.document then
        return 0
    end
    local doc = self.ui.document
    local xp = (doc.getXPointer and doc:getXPointer())
        or (self.ui.rolling and self.ui.rolling.current_xp)
        or nil
    local page = tonumber(hint_page) or (doc.getCurrentPage and doc:getCurrentPage()) or 1
    local count = (doc.getPageCount and doc:getPageCount()) or 1
    return xhtml_mod.xpointer_to_utf16(s.indexed, xp, page, count, s.chapter.text or "")
end

function HJMY:recordPositionChange(hint_page)
    local s = self.active_session
    if not s or s.suppress_updates or s.switching then
        return
    end
    local offset = self:readCurrentUTF16Offset(hint_page)
    if offset == s.state.offset and not s.state.pending_sync then
        return
    end
    s.state.offset = offset
    s.state.pending_sync = true
    s.state.updated_at = os.time()
    self.cache:write_state(s.book_id, s.state)

    if self:isAutoSyncEnabled() then
        self:scheduleDebouncedSync(2.5)
    end
end

function HJMY:onPageUpdate(pageno)
    self:recordPositionChange(pageno)
end

function HJMY:onPosUpdate(_, pageno)
    self:recordPositionChange(pageno)
end

function HJMY:onSuspend()
    self.prefetch:cancel()
    if self.active_session and self:isAutoSyncEnabled() then
        self:recordPositionChange()
        self:flushProgressSyncFastOnExit()
    end
end

function HJMY:onCloseDocument()
    self:cancelTimers()
    self.prefetch:cancel()
    local s = self.active_session
    if s and not s.switching and self:isAutoSyncEnabled() then
        self:recordPositionChange()
        self:flushProgressSyncFastOnExit()
    end
    self:uninstallReaderHooks()
    self.active_session = nil
end

function HJMY:cancelTimers()
    if self.sync_timer then
        UIManager:unschedule(self.sync_timer)
        self.sync_timer = nil
    end
    if self.prefetch_timer then
        UIManager:unschedule(self.prefetch_timer)
        self.prefetch_timer = nil
    end
    if self.remote_check_timer then
        UIManager:unschedule(self.remote_check_timer)
        self.remote_check_timer = nil
    end
end

function HJMY:scheduleDebouncedSync(delay_sec)
    if self.sync_timer then
        UIManager:unschedule(self.sync_timer)
        self.sync_timer = nil
    end
    self.sync_timer = function()
        self.sync_timer = nil
        self:flushProgressSync(true)
    end
    UIManager:scheduleIn(delay_sec or 2.5, self.sync_timer)
end

function HJMY:scheduleRemoteProgressCheck()
    local s = self.active_session
    if not s then
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        return
    end
    local book_id = s.book_id
    self.remote_check_timer = function()
        self.remote_check_timer = nil
        if not self.active_session or self.active_session.book_id ~= book_id then
            return
        end
        if NetworkMgr.isConnected and not NetworkMgr:isConnected() then
            return
        end
        local cat, err = api.fetch_catalog(base_url, book_id, false, self:apiOpts(6))
        if err or not cat then
            return
        end
        local remote_rev = tostring(cat.progressRevision or "")
        local resume = cat.resume or {}
        local remote_index = math.floor(tonumber(resume.index) or 0)
        local remote_offset = math.floor(tonumber(resume.offset) or 0)
        if remote_rev ~= "" and remote_rev ~= s.state.base_revision
            and (remote_index ~= s.state.index or math.abs(remote_offset - (s.state.offset or 0)) > 80) then
            self:promptConflictDialog(cat, false)
        end
    end
    UIManager:scheduleIn(0.8, self.remote_check_timer)
end

function HJMY:syncProgressManual()
    local s = self.active_session
    if not s then
        return
    end
    NetworkMgr:runWhenOnline(function()
        self.prefetch:cancel_sync()
        self:resetSyncBackoff()
        self:recordPositionChange()
        s.state.pending_sync = true
        self:flushProgressSync(false)
    end)
end

-- Fast best-effort flush used only during suspend/close when UIManager timers stop running.
-- Skips immediately if phone is already known unreachable (in backoff) so closing/sleeping never hangs.
function HJMY:flushProgressSyncFastOnExit()
    local s = self.active_session
    if not s or s.syncing or not s.state.pending_sync or not s.state.writable then
        return
    end
    if os.time() < (self.sync_backoff_until or 0) then
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        return
    end
    if NetworkMgr.isConnected and not NetworkMgr:isConnected() then
        return
    end
    local res, err = api.save_progress(base_url, {
        book_id = s.book_id,
        index = s.state.index or 0,
        offset = math.max(0, math.floor(tonumber(s.state.offset) or 0)),
        content_revision = tostring(s.state.content_revision or s.chapter.revision or ""),
        base_revision = tostring(s.state.base_revision or ""),
    }, self:apiOpts(1.5))
    if not err and res and res.ok then
        self:resetSyncBackoff()
        s.state.base_revision = tostring(res.revision or s.state.base_revision or "")
        s.state.pending_sync = false
        self.cache:write_state(s.book_id, s.state)
    elseif err and err.network then
        self.sync_fail_count = (self.sync_fail_count or 0) + 1
        self.sync_backoff_until = os.time() + math.min(60, 15 * self.sync_fail_count)
    end
end

function HJMY:flushProgressSync(silent)
    local s = self.active_session
    if not s or s.syncing or not s.state.pending_sync then
        if not silent and s then
            self:showToast(_("阅读进度已是最新，已与手机同步。"), 2)
        end
        return
    end
    if not s.state.writable then
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        return
    end
    if silent then
        if NetworkMgr.isConnected and not NetworkMgr:isConnected() then
            return
        end
        if os.time() < (self.sync_backoff_until or 0) then
            return
        end
        if self.prefetch:is_sync_running() then
            return
        end
    end

    local book_id = s.book_id
    local target_index = s.state.index or 0
    local target_offset = math.max(0, math.floor(tonumber(s.state.offset) or 0))
    local content_rev = tostring(s.state.content_revision or s.chapter.revision or "")
    local base_rev = tostring(s.state.base_revision or "")
    local params = {
        book_id = book_id,
        index = target_index,
        offset = target_offset,
        content_revision = content_rev,
        base_revision = base_rev,
    }

    -- Silent auto-sync runs in a background subprocess so page turning never blocks the UI thread.
    if silent and self.prefetch:has_subprocess() then
        local started = self.prefetch:sync_progress_async({
            cache = self.cache,
            book_id = book_id,
            base_url = base_url,
            params = params,
            timeout = 4,
            user_agent = self.user_agent,
        }, function(result)
            local cur = self.active_session
            if not cur or cur.book_id ~= book_id then
                return
            end
            if result and result.ok then
                self:resetSyncBackoff()
                cur.state.base_revision = tostring(result.revision or base_rev)
                if cur.state.index == target_index and cur.state.offset == target_offset then
                    cur.state.pending_sync = false
                else
                    self:scheduleDebouncedSync(2.0)
                end
                self.cache:write_state(cur.book_id, cur.state)
                return
            end
            if result and (result.status == 401 or result.status == 409) then
                self:resetSyncBackoff()
                self:handleSyncConflictOrExpired(result.status, true)
                return
            end
            if not result or result.network then
                self.sync_fail_count = (self.sync_fail_count or 0) + 1
                self.sync_backoff_until = os.time() + math.min(60, 15 * self.sync_fail_count)
            end
        end)
        if started then
            return
        end
    end

    s.syncing = true
    local res, err
    if silent then
        res, err = api.save_progress(base_url, params, self:apiOpts(2.5))
    else
        res, err = self:withLoadingNotice(_("正在同步阅读进度…"), function()
            return api.save_progress(base_url, params, self:apiOpts(12))
        end)
    end
    s.syncing = false

    if not err and res and res.ok then
        self:resetSyncBackoff()
        s.state.base_revision = tostring(res.revision or base_rev)
        if s.state.index == target_index and s.state.offset == target_offset then
            s.state.pending_sync = false
        end
        self.cache:write_state(s.book_id, s.state)
        if not silent then
            self:showToast(_("阅读进度已同步到红笺墨语。"), 2)
        end
        return
    end

    if not err then
        return
    end

    if err.network and silent then
        self.sync_fail_count = (self.sync_fail_count or 0) + 1
        self.sync_backoff_until = os.time() + math.min(60, 15 * self.sync_fail_count)
        return
    end

    -- Handle 401 (server restarted session) or 409 (phone moved to a newer position).
    if err.status == 401 or err.status == 409 then
        self:handleSyncConflictOrExpired(err.status, silent)
        return
    end

    logger.dbg("hjmy sync error:", err.status, err.message)
    if not silent then
        self:showToast(err.message, 4)
    end
end

function HJMY:handleSyncConflictOrExpired(status, silent)
    local s = self.active_session
    if not s or s.conflict_open then
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        return
    end

    local cat, cat_err = api.fetch_catalog(base_url, s.book_id, false, self:apiOpts(10))
    if cat_err or not cat then
        if not silent and cat_err then
            self:showToast(cat_err.message, 4)
        end
        return
    end

    local remote_rev = tostring(cat.progressRevision or "")
    local resume = cat.resume or {}
    local remote_index = math.floor(tonumber(resume.index) or 0)
    local remote_offset = math.floor(tonumber(resume.offset) or 0)

    -- If server restarted (401) and phone progress did not diverge, silently rebind and retry once.
    if status == 401 and (remote_rev == s.state.base_revision
        or (remote_index == s.state.index and math.abs(remote_offset - (s.state.offset or 0)) <= 40)) then
        local fresh_ch = api.fetch_chapter(base_url, s.book_id, s.state.index or 0, self:apiOpts(10))
        if fresh_ch and fresh_ch.revision then
            s.state.content_revision = tostring(fresh_ch.revision)
            s.chapter.revision = s.state.content_revision
            self.cache:write_chapter(s.book_id, s.state.index or 0, fresh_ch)
        end
        s.state.base_revision = remote_rev
        self.cache:write_state(s.book_id, s.state)
        local retry_res, retry_err = api.save_progress(base_url, {
            book_id = s.book_id,
            index = s.state.index or 0,
            offset = s.state.offset or 0,
            content_revision = s.state.content_revision or "",
            base_revision = s.state.base_revision or "",
        }, self:apiOpts(8))
        if not retry_err and retry_res and retry_res.ok then
            s.state.base_revision = tostring(retry_res.revision or s.state.base_revision)
            s.state.pending_sync = false
            self.cache:write_state(s.book_id, s.state)
            if not silent then
                self:showToast(_("已重新连接并同步进度到手机。"), 2)
            end
            return
        end
    end

    self:promptConflictDialog(cat, true)
end

function HJMY:promptConflictDialog(cat, allow_force_push)
    local s = self.active_session
    if not s or s.conflict_open then
        return
    end
    s.conflict_open = true

    local chapters = cat.chapters or s.state.chapters or {}
    local resume = cat.resume or {}
    local remote_index = math.max(0, math.min(math.max(0, #chapters - 1), math.floor(tonumber(resume.index) or 0)))
    local remote_offset = math.max(0, math.floor(tonumber(resume.offset) or 0))
    local remote_rev = tostring(cat.progressRevision or "")
    local remote_title = chapters[remote_index + 1] or ("第 " .. tostring(remote_index + 1) .. " 章")

    local local_index = s.state.index or 0
    local local_title = chapters[local_index + 1] or ("第 " .. tostring(local_index + 1) .. " 章")

    UIManager:show(ConfirmBox:new{
        text = string.format(
            "手机端阅读进度已变化：\n• 手机当前：%s\n• 本机当前：%s\n\n选择「拉取手机进度」立即同步跳转，或「以本机为准」覆盖手机位置。",
            remote_title,
            local_title
        ),
        ok_text = _("拉取手机进度"),
        cancel_text = allow_force_push and _("以本机为准") or _("留在当前页"),
        dismiss_callback = function()
            s.conflict_open = false
        end,
        ok_callback = function()
            s.conflict_open = false
            s.state.chapters = chapters
            s.state.base_revision = remote_rev
            s.state.pending_sync = false
            s.switching = true
            local remote_fraction = math.max(0, math.min(1, tonumber(resume.fraction) or 0))
            local ok = self:fetchAndOpenChapter(s.book_id, s.state, remote_index, "offset", remote_offset, false, {
                fraction = remote_fraction,
            })
            if not ok and self.active_session == s then
                s.switching = false
            end
        end,
        cancel_callback = function()
            s.conflict_open = false
            if not allow_force_push then
                return
            end
            local base_url = self:getServerURL()
            if not base_url then return end
            -- Re-fetch current chapter revision in case content filter/revision changed, then push with fresh baseRevision.
            local fresh_ch = api.fetch_chapter(base_url, s.book_id, local_index, self:apiOpts(12))
            if fresh_ch and fresh_ch.revision then
                s.state.content_revision = tostring(fresh_ch.revision)
                s.chapter.revision = s.state.content_revision
                self.cache:write_chapter(s.book_id, local_index, fresh_ch)
            end
            s.state.base_revision = remote_rev
            local res, push_err = api.save_progress(base_url, {
                book_id = s.book_id,
                index = local_index,
                offset = s.state.offset or 0,
                content_revision = s.state.content_revision or "",
                base_revision = remote_rev,
            }, self:apiOpts(12))
            if not push_err and res and res.ok then
                self:resetSyncBackoff()
                s.state.base_revision = tostring(res.revision or remote_rev)
                s.state.pending_sync = false
                self.cache:write_state(s.book_id, s.state)
                self:showToast(_("已将本机阅读进度覆盖同步到手机。"), 2.5)
            elseif push_err then
                self:showToast(push_err.message, 4)
            end
        end,
    })
end

-- MARK: - One-Click OTA Plugin Self-Update from Phone

function HJMY:checkAndUpdatePlugin()
    if not PLUGIN_DIR then
        self:showToast(_("无法定位当前插件安装目录，请手动解压覆盖更新。"), 4)
        return
    end
    local base_url = self:getServerURL()
    if not base_url then
        self:promptServerURL(function()
            self:checkAndUpdatePlugin()
        end)
        return
    end

    NetworkMgr:runWhenOnline(function()
        self:resetSyncBackoff()
        local bundle, err = self:withLoadingNotice(_("正在从红笺墨语获取最新插件…"), function()
            return api.fetch_plugin_bundle(base_url, self:apiOpts(15))
        end)
        if err or not bundle then
            self:showToast((err and err.message) or _("获取插件更新失败。"), 4)
            return
        end

        local remote_ver = tostring(bundle.version or "")
        local files = bundle.files
        if type(files) ~= "table" or #files == 0 then
            self:showToast(_("手机端返回的插件文件清单为空。"), 4)
            return
        end

        for _, entry in ipairs(files) do
            local name = type(entry) == "table" and entry.name or nil
            local content = type(entry) == "table" and entry.content or nil
            if type(name) ~= "string" or not name:match("^[%w_]+%.lua$") or type(content) ~= "string" or content == "" then
                self:showToast(_("插件更新包校验失败，已取消写入。"), 4)
                return
            end
        end

        local function perform_write()
            for _, entry in ipairs(files) do
                local dst = PLUGIN_DIR .. "/" .. entry.name
                local ok, werr = cache_mod.write_file_atomic(dst, entry.content)
                if not ok then
                    self:showToast("写入插件文件失败：" .. tostring(werr), 4)
                    return
                end
            end
            if remote_ver ~= "" then
                self.remote_plugin_version = remote_ver
            end
            UIManager:show(ConfirmBox:new{
                text = string.format("红笺墨语插件已更新至 v%s。\n重启 KOReader 后生效，是否立即重启？", remote_ver ~= "" and remote_ver or self.plugin_version),
                ok_text = _("立即重启"),
                cancel_text = _("稍后重启"),
                ok_callback = function()
                    if UIManager.restartKOReader then
                        UIManager:restartKOReader()
                    else
                        self:showToast(_("请手动退出并重新打开 KOReader。"), 4)
                    end
                end,
            })
        end

        if remote_ver ~= "" and remote_ver == self.plugin_version then
            UIManager:show(ConfirmBox:new{
                text = string.format("当前插件已是最新版本（v%s）。是否仍重新覆盖安装？", self.plugin_version),
                ok_text = _("重新覆盖"),
                cancel_text = _("不用了"),
                ok_callback = perform_write,
            })
        else
            perform_write()
        end
    end)
end

return HJMY

"""#
        )
    ]

    /// 生成可直接解压至 KOReader plugins/ 目录的标准 Stored ZIP 归档（纯 Foundation，无外部压缩依赖）。
    static func zipData() -> Data {
        var output = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for file in files {
            let nameData = Data(file.relativePath.utf8)
            let payload = Data(file.content.utf8)
            guard entryCount < UInt16.max,
                  nameData.count <= Int(UInt16.max),
                  payload.count <= Int(UInt32.max),
                  output.count <= Int(UInt32.max) else {
                continue
            }

            let crc = crc32(payload)
            let size = UInt32(payload.count)
            let localOffset = UInt32(output.count)
            let flags: UInt16 = nameData.contains(where: { $0 >= 0x80 }) ? 0x0800 : 0

            // Local file header
            output.appendLE32(0x04034b50)
            output.appendLE16(20) // version needed
            output.appendLE16(flags)
            output.appendLE16(0) // method: store
            output.appendLE16(0) // mod time
            output.appendLE16(0) // mod date
            output.appendLE32(crc)
            output.appendLE32(size)
            output.appendLE32(size)
            output.appendLE16(UInt16(nameData.count))
            output.appendLE16(0) // extra length
            output.append(nameData)
            output.append(payload)

            // Central directory header (Unix 0644 regular file attributes)
            centralDirectory.appendLE32(0x02014b50)
            centralDirectory.appendLE16(0x0314) // version made by: Unix + 2.0
            centralDirectory.appendLE16(20) // version needed
            centralDirectory.appendLE16(flags)
            centralDirectory.appendLE16(0) // method: store
            centralDirectory.appendLE16(0) // mod time
            centralDirectory.appendLE16(0) // mod date
            centralDirectory.appendLE32(crc)
            centralDirectory.appendLE32(size)
            centralDirectory.appendLE32(size)
            centralDirectory.appendLE16(UInt16(nameData.count))
            centralDirectory.appendLE16(0) // extra length
            centralDirectory.appendLE16(0) // comment length
            centralDirectory.appendLE16(0) // disk start
            centralDirectory.appendLE16(0) // internal attrs
            centralDirectory.appendLE32(0x81A40000) // external attrs: -rw-r--r--
            centralDirectory.appendLE32(localOffset)
            centralDirectory.append(nameData)

            entryCount += 1
        }

        let centralOffset = UInt32(output.count)
        let centralSize = UInt32(centralDirectory.count)
        output.append(centralDirectory)

        // End of central directory record
        output.appendLE32(0x06054b50)
        output.appendLE16(0) // disk number
        output.appendLE16(0) // disk with CD
        output.appendLE16(entryCount)
        output.appendLE16(entryCount)
        output.appendLE32(centralSize)
        output.appendLE32(centralOffset)
        output.appendLE16(0) // comment length
        return output
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let lookup = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[lookup] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendLE32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
