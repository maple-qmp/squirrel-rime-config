-- 方案 2A：按需本地 AI 整句纠偏与多风格润色滤镜
-- 仅在当前未提交的同一次组词会话中通过 ai_fix_processor 触发并命中时，将纠偏/换候选/5 风格润色结果置顶（标记 ✦AI / ✦AI·换 / ✦AI·无更多 / ✦纠错 / ✦精简 / ✦职场 / ✦委婉 / ✦英文）、保留 preedit 并去重。
-- 未触发、输入变更或降级时零改动透传原候选。

local ACTIVE_KEY = "__rime_ai_fix_active"

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return s:match("^[ \t\r\n\v\f]*(.-)[ \t\r\n\v\f]*$") or ""
end

local function normalize_ascii_letters(s)
    if type(s) ~= "string" then
        return ""
    end
    local out = s:gsub("ü", "u"):gsub("Ü", "u")
    out = out:gsub("[^A-Za-z]", ""):lower():gsub("v", "u")
    return out
end

local function preedit_matches_slice(preedit, slice)
    if type(preedit) ~= "string" or #trim(preedit) == 0 then
        return false
    end
    if type(slice) ~= "string" or #trim(slice) == 0 then
        return true
    end
    local slice_letters = normalize_ascii_letters(slice)
    if #slice_letters == 0 then
        return true
    end
    if slice:find("[A-Z]") and not preedit:find("[A-Z]") then
        return false
    end
    return normalize_ascii_letters(preedit) == slice_letters
end

local function cand_covers_range(cand, c_start, c_end)
    if not cand then
        return false
    end
    if type(cand.start) == "number" and type(cand._end) == "number" then
        return cand.start == c_start and cand._end == c_end
    end
    return true
end

local function resolve_filter_preedit(active, cand, target_slice, c_start, c_end)
    if preedit_matches_slice(active.preedit, target_slice) then
        return active.preedit
    end
    if cand and cand_covers_range(cand, c_start, c_end) and preedit_matches_slice(cand.preedit, target_slice) then
        active.preedit = cand.preedit
        return cand.preedit
    end
    local fallback = (#target_slice > 0) and target_slice or ""
    active.preedit = fallback
    return fallback
end

local function collect_valid_candidates(active)
    local raw_list = {}
    if type(active.candidates) == "table" and #active.candidates > 0 then
        raw_list = active.candidates
    elseif type(active.text) == "string" and #active.text > 0 then
        raw_list = {
            {
                text = active.text,
                label = active.label,
                cand_type = active.cand_type,
            },
        }
    end

    local valid_items = {}
    local seen_texts = {}
    for _, item in ipairs(raw_list) do
        if type(item) == "table" and type(item.text) == "string" and #item.text > 0 and not seen_texts[item.text] then
            seen_texts[item.text] = true
            valid_items[#valid_items + 1] = {
                text = item.text,
                label = (type(item.label) == "string" and #item.label > 0) and item.label
                    or ((type(active.label) == "string" and #active.label > 0) and active.label or "✦AI"),
                cand_type = (type(item.cand_type) == "string" and #item.cand_type > 0) and item.cand_type
                    or ((type(active.cand_type) == "string" and #active.cand_type > 0) and active.cand_type or "ai_fix"),
            }
        end
    end
    return valid_items, seen_texts
end

local function build_ai_candidate(item, seg, c_start, c_end, active)
    local cand_type = item.cand_type
    local label = item.label
    local start_pos = (type(c_start) == "number") and c_start
        or ((type(active.cand_start) == "number") and active.cand_start or seg.start)
    local end_pos = (type(c_end) == "number" and c_end > start_pos) and c_end
        or ((type(active.cand_end) == "number" and active.cand_end > start_pos) and active.cand_end or seg._end)
    return Candidate(cand_type, start_pos, end_pos, item.text, label)
end

local function yield_ai_candidates(valid_items, active, seg, c_start, c_end, preedit)
    for _, item in ipairs(valid_items) do
        local ai_cand = build_ai_candidate(item, seg, c_start, c_end, active)
        if type(preedit) == "string" and #preedit > 0 then
            ai_cand.preedit = preedit
        end
        yield(ai_cand)
    end
end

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

    local valid_items, seen_texts = collect_valid_candidates(active)
    if #valid_items == 0 then
        _G[ACTIVE_KEY] = nil
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local c_start = (type(active.cand_start) == "number") and active.cand_start or seg.start
    local c_end = (type(active.cand_end) == "number" and active.cand_end > c_start) and active.cand_end or seg._end
    local target_slice = input_str:sub(c_start + 1, c_end)

    local yielded_ai = false
    for cand in input:iter() do
        if not yielded_ai then
            yielded_ai = true
            local preedit = resolve_filter_preedit(active, cand, target_slice, c_start, c_end)
            yield_ai_candidates(valid_items, active, seg, c_start, c_end, preedit)
        end
        if not seen_texts[cand.text] then
            yield(cand)
        end
    end

    if not yielded_ai then
        local preedit = resolve_filter_preedit(active, nil, target_slice, c_start, c_end)
        yield_ai_candidates(valid_items, active, seg, c_start, c_end, preedit)
    end
end

return ai_fix_filter
