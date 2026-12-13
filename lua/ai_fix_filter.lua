-- 方案 2A：按需本地 AI 整句纠偏滤镜
-- 仅在当前未提交的同一次组词会话中通过 ai_fix_processor 触发并命中时，将 AI 候选置顶第 1 位（标记 ✦AI）、保留 preedit 并去重。
-- 未触发、输入变更或降级时零改动透传原候选。

local ACTIVE_KEY = "__rime_ai_fix_active"

local function ai_fix_filter(input, env)
    local active = _G[ACTIVE_KEY]
    local context = env and env.engine and env.engine.context
    if type(active) ~= "table" or not context or not context:is_composing() then
        if type(active) == "table" and context and not context:is_composing() then
            _G[ACTIVE_KEY] = nil
        end
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local input_str = context.input or ""
    local comp = context.composition
    local seg = (comp and not comp:empty()) and comp:back() or nil
    if #input_str == 0 or not seg then
        _G[ACTIVE_KEY] = nil
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    if active.input ~= input_str or active.seg_start ~= seg.start or active.seg_end ~= seg._end then
        _G[ACTIVE_KEY] = nil
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local ai_text = active.text
    if type(ai_text) ~= "string" or #ai_text == 0 then
        _G[ACTIVE_KEY] = nil
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local yielded_ai = false
    for cand in input:iter() do
        if not yielded_ai then
            yielded_ai = true
            local preedit = active.preedit
            if (type(preedit) ~= "string" or #preedit == 0) and type(cand.preedit) == "string" then
                preedit = cand.preedit
                active.preedit = preedit
            end
            local ai_cand = Candidate("ai_fix", seg.start, seg._end, ai_text, "✦AI")
            if type(preedit) == "string" and #preedit > 0 then
                ai_cand.preedit = preedit
            end
            yield(ai_cand)
        end
        if cand.text ~= ai_text then
            yield(cand)
        end
    end

    if not yielded_ai then
        local ai_cand = Candidate("ai_fix", seg.start, seg._end, ai_text, "✦AI")
        if type(active.preedit) == "string" and #active.preedit > 0 then
            ai_cand.preedit = active.preedit
        end
        yield(ai_cand)
    end
end

return ai_fix_filter
