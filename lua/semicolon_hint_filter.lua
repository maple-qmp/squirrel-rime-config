-- 为单按分号 ";" 产出的全角 / 半角候选项添加直观注释（全角 / 半角）
local FULLWIDTH_SEMICOLON = "\xEF\xBC\x9B" -- U+FF1B 「；」
local HALFWIDTH_SEMICOLON = ";"            -- U+003B 「;」

local function semicolon_hint_filter(input, env)
    local code = env.engine.context.input or ""
    for cand in input:iter() do
        if cand.type == "punct" and code:sub(cand.start + 1, cand._end) == ";" then
            local genuine = (cand.get_genuine and cand:get_genuine()) or cand
            if cand.text == FULLWIDTH_SEMICOLON then
                genuine.comment = "全角"
            elseif cand.text == HALFWIDTH_SEMICOLON then
                genuine.comment = "半角"
            end
        end
        yield(cand)
    end
end

return semicolon_hint_filter
