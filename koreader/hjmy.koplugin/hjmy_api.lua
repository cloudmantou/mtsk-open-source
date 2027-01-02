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
