-- 为分号英文前缀（;React / ;HTTP）补齐自动大小写（雾凇默认 autocap_filter 会跳过标点开头编码），
-- 并在正常混输（abc）模式下保持用户生词前缀补全不抢占完整汉语词条的首选位置
local ok_en_user, en_user = pcall(require, "en_prefix_fallback")

local function en_prefix_autocap(input, env)
    local code = env.engine.context.input or ""
    if code:sub(1, 1) == ";" and #code >= 2 then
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
        return
    end

    if code:find("^[A-Za-z]+$") ~= nil and ok_en_user and en_user and en_user.has_word then
        local code_lower = code:lower()
        local pending = {}
        local flushed = false
        for cand in input:iter() do
            if not flushed
                and #pending < 5
                and cand.type == "completion"
                and cand.text:lower() ~= code_lower
                and en_user.has_word(cand.text)
            then
                table.insert(pending, cand)
            else
                if not flushed then
                    flushed = true
                    if #pending > 0 then
                        if cand._end == #code and cand.type ~= "completion" then
                            yield(cand)
                            for _, pc in ipairs(pending) do
                                yield(pc)
                            end
                        else
                            for _, pc in ipairs(pending) do
                                yield(pc)
                            end
                            yield(cand)
                        end
                    else
                        yield(cand)
                    end
                else
                    yield(cand)
                end
            end
        end
        if not flushed then
            for _, pc in ipairs(pending) do
                yield(pc)
            end
        end
        return
    end

    for cand in input:iter() do
        yield(cand)
    end
end

return en_prefix_autocap
