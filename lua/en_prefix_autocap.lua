-- 为分号英文前缀（;React / ;HTTP）补齐自动大小写（雾凇默认 autocap_filter 会跳过标点开头编码）
local function en_prefix_autocap(input, env)
    local code = env.engine.context.input
    if code:sub(1, 1) ~= ";" or #code < 2 then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end
    local body = code:sub(2)
    local all_upper = body:find("^%u%u+") ~= nil
    local cap_first = (not all_upper) and (body:find("^%u") ~= nil)
    if not all_upper and not cap_first then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end
    for cand in input:iter() do
        local text = cand.text
        if cand.type ~= "en_raw" and text:find("^[%a][%w%p]*$") then
            if all_upper then
                text = text:upper()
            elseif cap_first then
                text = text:gsub("^%a", string.upper)
            end
            yield(Candidate(cand.type, cand.start, cand._end, text, cand.comment))
        else
            yield(cand)
        end
    end
end

return en_prefix_autocap
