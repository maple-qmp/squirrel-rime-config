-- 方案 2A：按需本地 AI 整句纠偏滤镜
-- 仅在用户主动通过 ai_fix_processor 触发并命中当前输入缓存时，将 AI 候选置顶第 1 位（标记 ✦AI）并去重。
-- 未触发或请求失败时零改动透传原候选。

local CACHE_KEY = "__rime_ai_fix_cache"

local function ai_fix_filter(input, env)
    local cache = _G[CACHE_KEY]
    local context = env and env.engine and env.engine.context
    if type(cache) ~= "table" or type(cache.entries) ~= "table" or not context then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local input_str = context.input or ""
    local comp = context.composition
    local seg = (comp and not comp:empty()) and comp:back() or nil
    if #input_str == 0 or not seg then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local cache_key = input_str .. "|" .. tostring(seg.start) .. ":" .. tostring(seg._end)
    local entry = cache.entries[cache_key]
    if not entry or type(entry.text) ~= "string" or #entry.text == 0 then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local ai_text = entry.text
    local ai_cand = Candidate("ai_fix", seg.start, seg._end, ai_text, "✦AI")
    yield(ai_cand)

    for cand in input:iter() do
        if cand.text ~= ai_text then
            yield(cand)
        end
    end
end

return ai_fix_filter
