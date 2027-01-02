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
