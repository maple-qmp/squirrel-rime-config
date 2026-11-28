-- 为分号英文前缀（en_lookup）提供词库外生词兜底
local function en_prefix_fallback(input, seg, env)
    if not seg:has_tag("en_lookup") then
        return
    end
    local raw = input:sub(1, 1) == ";" and input:sub(2) or input
    if #raw > 0 then
        local cand = Candidate("en_raw", seg.start, seg._end, raw, "")
        cand.quality = -100
        yield(cand)
    end
end

return en_prefix_fallback
