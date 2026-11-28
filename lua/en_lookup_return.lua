-- 在分号英文模式（en_lookup）下，按回车键直接确认并上屏当前高亮候选项，
-- 避免触发默认 editor/bindings/Return: commit_raw_input 上屏原始 ";xxx" 编码。
-- 不影响普通中英混输（abc）模式或单按分号（punct）模式的回车行为。

local kAccepted = 1
local kNoop = 2

local function en_lookup_return(key, env)
    if key:release() then
        return kNoop
    end

    local repr = key:repr()
    if repr ~= "Return" and repr ~= "KP_Enter" then
        return kNoop
    end

    if key:ctrl() or key:alt() or key:super() or key:shift() then
        return kNoop
    end

    local context = env.engine.context
    if not context or not context:has_menu() then
        return kNoop
    end

    local comp = context.composition
    if not comp or comp:empty() then
        return kNoop
    end

    local seg = comp:back()
    if not seg or not seg:has_tag("en_lookup") then
        return kNoop
    end

    if context.confirm then
        context:confirm()
    end
    if context:is_composing() then
        context:commit()
    end
    return kAccepted
end

return en_lookup_return
