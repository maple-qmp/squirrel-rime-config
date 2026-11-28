-- 个人快捷短语置顶滤镜（读取 ~/Library/Rime/my_phrases_private.txt，chmod 600）
-- 仅在当前整串输入精确命中触发码时将个人短语置顶，不影响正常长句输入

local M = {}

local function split_tabs(line)
    local fields = {}
    local start = 1
    while true do
        local pos = line:find("\t", start, true)
        if not pos then
            table.insert(fields, line:sub(start))
            break
        end
        table.insert(fields, line:sub(start, pos - 1))
        start = pos + 1
    end
    return fields
end

function M.init(env)
    M.map = {}
    local user_dir = rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir() or ""
    if user_dir == "" then
        return
    end
    local f = io.open(user_dir .. "/my_phrases_private.txt", "r")
    if not f then
        return
    end
    for line in f:lines() do
        if #line > 0 and line:sub(1, 1) ~= "#" then
            local cols = split_tabs(line)
            local text = cols[1]
            local code = cols[2]
            local weight = tonumber(cols[3]) or 1
            if text and code and #text > 0 and #code > 0 then
                local key = code:lower()
                if not M.map[key] then
                    M.map[key] = {}
                end
                table.insert(M.map[key], { text = text, weight = weight })
            end
        end
    end
    f:close()
    for _, list in pairs(M.map) do
        table.sort(list, function(a, b) return a.weight > b.weight end)
    end
end

function M.func(input, env)
    local code = env.engine.context.input
    local list = code and M.map[code:lower()] or nil
    if list then
        for _, item in ipairs(list) do
            yield(Candidate("my_phrase", 0, #code, item.text, ""))
        end
    end
    for cand in input:iter() do
        yield(cand)
    end
end

return M
