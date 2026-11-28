-- 为分号英文前缀（en_lookup）与中英混输（abc）提供生词自动记忆、词库外兜底及实时词库补全
-- 数据源：~/Library/Rime/en_user_private.txt（chmod 600，仅本地存储）

local M = {
    path = nil,
    words = {},
    by_lower = {},
    last_raw = nil,
    last_check = 0,
}

local HEADER_LINE = "# 个人英文生词本（由 ;生词 自动记忆，每行一个词；删掉对应行保存即可实时遗忘）\n"
local RELOAD_INTERVAL_SEC = 2

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

local function is_valid_word(word)
    return type(word) == "string"
        and #word >= 2
        and #word <= 64
        and word:find("^[A-Za-z][A-Za-z0-9_.-]*[A-Za-z0-9]$") ~= nil
end

local function load_words(force)
    if not M.path or M.path == "" then
        return
    end
    local now = os.time()
    if not force and M.last_raw ~= nil and (now - M.last_check) < RELOAD_INTERVAL_SEC then
        return
    end
    M.last_check = now

    local raw = ""
    local f = io.open(M.path, "r")
    if f then
        raw = f:read("*a") or ""
        f:close()
    end

    if raw == M.last_raw then
        return
    end

    local words = {}
    local by_lower = {}
    for line in raw:gmatch("([^\r\n]+)") do
        local trimmed = trim(line)
        if #trimmed > 0 and trimmed:sub(1, 1) ~= "#" then
            local first_col = trimmed:match("^([^\t]+)")
            local word = first_col and trim(first_col) or ""
            if is_valid_word(word) then
                local lower = word:lower()
                if not by_lower[lower] then
                    local entry = {
                        word = word,
                        lower = lower,
                        order = #words + 1,
                    }
                    table.insert(words, entry)
                    by_lower[lower] = entry
                end
            end
        end
    end

    M.words = words
    M.by_lower = by_lower
    M.last_raw = raw
end

local function save_word(word)
    if not M.path or M.path == "" or not is_valid_word(word) then
        return false
    end

    load_words(true)
    local lower = word:lower()
    if M.by_lower[lower] then
        return false
    end

    local existed = false
    local rf = io.open(M.path, "r")
    if rf then
        existed = true
        rf:close()
    end

    local f = io.open(M.path, "a")
    if not f then
        return false
    end

    local chunk
    if not existed then
        chunk = HEADER_LINE .. word .. "\n"
    elseif M.last_raw and #M.last_raw > 0 and M.last_raw:sub(-1) ~= "\n" then
        chunk = "\n" .. word .. "\n"
    else
        chunk = word .. "\n"
    end

    f:write(chunk)
    f:close()

    if not existed and os and os.execute then
        local escaped = "'" .. M.path:gsub("'", "'\\''") .. "'"
        pcall(os.execute, "chmod 600 " .. escaped)
    end

    local entry = {
        word = word,
        lower = lower,
        order = #M.words + 1,
    }
    table.insert(M.words, entry)
    M.by_lower[lower] = entry
    M.last_raw = (M.last_raw or "") .. chunk
    M.last_check = os.time()
    return true
end

local function collect_matches(q, allow_prefix, max_prefix)
    local exact = M.by_lower[q]
    local prefixes = {}
    if allow_prefix then
        local qlen = #q
        for _, entry in ipairs(M.words) do
            if #entry.lower > qlen and entry.lower:sub(1, qlen) == q then
                table.insert(prefixes, entry)
            end
        end
        table.sort(prefixes, function(a, b)
            if #a.lower ~= #b.lower then
                return #a.lower < #b.lower
            end
            return a.order > b.order
        end)
        while #prefixes > max_prefix do
            table.remove(prefixes)
        end
    end
    return exact, prefixes
end

function M.has_word(text)
    return type(text) == "string" and M.by_lower[text:lower()] ~= nil
end

function M.init(env)
    local user_dir = rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir() or ""
    if user_dir ~= "" then
        M.path = user_dir .. "/en_user_private.txt"
    else
        M.path = nil
    end
    load_words(true)

    local context = env and env.engine and env.engine.context
    if context and context.commit_notifier then
        env.commit_notifier = context.commit_notifier:connect(function(ctx)
            local comp = ctx.composition
            if not comp or comp:empty() then
                return
            end
            local seg = comp:back()
            if not seg or not seg:has_tag("en_lookup") then
                return
            end
            local cand = ctx:get_selected_candidate()
            if not cand and seg.get_selected_candidate then
                cand = seg:get_selected_candidate()
            end
            if not cand then
                return
            end
            local genuine = (cand.get_genuine and cand:get_genuine()) or cand
            if genuine.type ~= "en_raw" then
                return
            end
            local commit_text = ctx:get_commit_text()
            if commit_text ~= cand.text then
                return
            end
            save_word(cand.text)
        end)
    end
end

function M.fini(env)
    if env and env.commit_notifier then
        env.commit_notifier:disconnect()
        env.commit_notifier = nil
    end
end

function M.func(input, seg, env)
    load_words(false)

    if seg:has_tag("en_lookup") then
        local raw = input:sub(1, 1) == ";" and input:sub(2) or input
        if #raw == 0 then
            return
        end
        local exact, prefixes = collect_matches(raw:lower(), true, 10)
        if exact then
            local c = Candidate("en_user", seg.start, seg._end, exact.word, "")
            c.quality = 2.0
            yield(c)
        end
        for i = 1, math.min(#prefixes, 10) do
            local c = Candidate("completion", seg.start, seg._end, prefixes[i].word, "")
            c.quality = 1.2 - i * 0.001
            yield(c)
        end
        local fb = Candidate("en_raw", seg.start, seg._end, raw, "")
        fb.quality = -100
        yield(fb)
    elseif seg:has_tag("abc") then
        if #input < 2 or not input:find("^[A-Za-z]+$") then
            return
        end
        local allow_prefix = (#input >= 3) or (input:find("^%u") ~= nil)
        local exact, prefixes = collect_matches(input:lower(), allow_prefix, 5)
        if exact then
            local c = Candidate("en_user", seg.start, seg._end, exact.word, "")
            c.quality = 1.5
            yield(c)
        end
        for i = 1, math.min(#prefixes, 5) do
            local c = Candidate("completion", seg.start, seg._end, prefixes[i].word, "")
            c.quality = 1.35 - i * 0.001
            yield(c)
        end
    end
end

return M
