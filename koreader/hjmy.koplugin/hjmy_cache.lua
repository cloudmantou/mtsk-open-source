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
