-- 根据会话前文自动判断句号（"." vs "。"）、斜杠（"/" vs "、"）与冒号（":" vs "："），并支持 AI 斜杠命令实时直通
-- 只读 context.commit_history，不修改或清空引擎自身的 commit_history

local M = {}

local kRejected = 0
local kAccepted = 1
local kNoop = 2

local MAX_CHARS = 64

local MODIFIER_KEYS = {
    Shift_L = true,
    Shift_R = true,
    Control_L = true,
    Control_R = true,
    Alt_L = true,
    Alt_R = true,
    Super_L = true,
    Super_R = true,
    Meta_L = true,
    Meta_R = true,
    Caps_Lock = true,
    Num_Lock = true,
    Scroll_Lock = true,
}

local RESET_KEYS = {
    Return = true,
    KP_Enter = true,
    Escape = true,
    Tab = true,
    ISO_Left_Tab = true,
    Left = true,
    Right = true,
    Up = true,
    Down = true,
    Home = true,
    End = true,
    Prior = true,
    Next = true,
    Page_Up = true,
    Page_Down = true,
    KP_Left = true,
    KP_Right = true,
    KP_Up = true,
    KP_Down = true,
    KP_Home = true,
    KP_End = true,
    KP_Prior = true,
    KP_Next = true,
    Delete = true,
    KP_Delete = true,
}

local KEYPAD_ASCII = {
    KP_0 = "0",
    KP_1 = "1",
    KP_2 = "2",
    KP_3 = "3",
    KP_4 = "4",
    KP_5 = "5",
    KP_6 = "6",
    KP_7 = "7",
    KP_8 = "8",
    KP_9 = "9",
    KP_Decimal = ".",
}

local SLASH_CMD_KEYPAD = {
    KP_0 = "0",
    KP_1 = "1",
    KP_2 = "2",
    KP_3 = "3",
    KP_4 = "4",
    KP_5 = "5",
    KP_6 = "6",
    KP_7 = "7",
    KP_8 = "8",
    KP_9 = "9",
    KP_Decimal = ".",
    KP_Divide = "/",
    KP_Subtract = "-",
    KP_Add = "+",
    KP_Equal = "=",
}

local SPECIAL_SLASH_TAGS = {
    "url",
    "calculator",
    "email",
    "punct",
    "radical_lookup",
    "unicode",
    "number",
    "gregorian_to_lunar",
    "underscore",
}

local SPECIAL_COLON_EXTRA_TAGS = {
    "en_lookup",
}

local function utf8_char_len(text, i, n)
    local b = text:byte(i)
    if b < 0x80 then
        return 1
    elseif b >= 0xC2 and b <= 0xDF and i + 1 <= n then
        local b2 = text:byte(i + 1)
        if b2 >= 0x80 and b2 <= 0xBF then
            return 2
        end
    elseif b >= 0xE0 and b <= 0xEF and i + 2 <= n then
        local b2, b3 = text:byte(i + 1, i + 2)
        if b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF then
            return 3
        end
    elseif b >= 0xF0 and b <= 0xF4 and i + 3 <= n then
        local b2, b3, b4 = text:byte(i + 1, i + 3)
        if b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF and b4 >= 0x80 and b4 <= 0xBF then
            return 4
        end
    end
    return 1
end

local function append_utf8_chars(buf, text, max_len)
    if not text or #text == 0 then
        return
    end
    local i = 1
    local n = #text
    while i <= n do
        local char_len = utf8_char_len(text, i, n)
        buf[#buf + 1] = text:sub(i, i + char_len - 1)
        i = i + char_len
    end
    local excess = #buf - max_len
    if excess > 0 then
        local keep = #buf - excess
        for j = 1, keep do
            buf[j] = buf[j + excess]
        end
        for j = keep + 1, #buf do
            buf[j] = nil
        end
    end
end

local function last_utf8_char(text)
    if not text or #text == 0 then
        return nil
    end
    local i = 1
    local n = #text
    local last = nil
    while i <= n do
        local char_len = utf8_char_len(text, i, n)
        last = text:sub(i, i + char_len - 1)
        i = i + char_len
    end
    return last
end

local function utf8_codepoint(ch)
    if not ch or #ch == 0 then
        return nil
    end
    local len = #ch
    local b1 = ch:byte(1)
    if len == 1 and b1 < 0x80 then
        return b1
    elseif len == 2 then
        local b2 = ch:byte(2)
        if b1 >= 0xC2 and b1 <= 0xDF and b2 >= 0x80 and b2 <= 0xBF then
            return (b1 - 0xC0) * 64 + (b2 - 0x80)
        end
    elseif len == 3 then
        local b2, b3 = ch:byte(2, 3)
        if b1 >= 0xE0 and b1 <= 0xEF and b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF then
            return ((b1 - 0xE0) * 64 + (b2 - 0x80)) * 64 + (b3 - 0x80)
        end
    elseif len == 4 then
        local b2, b3, b4 = ch:byte(2, 4)
        if b1 >= 0xF0 and b1 <= 0xF4 and b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF and b4 >= 0x80 and b4 <= 0xBF then
            return (((b1 - 0xF0) * 64 + (b2 - 0x80)) * 64 + (b3 - 0x80)) * 64 + (b4 - 0x80)
        end
    end
    return nil
end

local function snapshot_history(context)
    local history = context.commit_history
    if not history or history:empty() then
        return {}
    end
    local raw = history:to_table()
    local snap = {}
    for i = 1, #raw do
        local rec = raw[i]
        snap[i] = {
            type = rec.type or "",
            text = rec.text or "",
        }
    end
    return snap
end

local function records_equal(a, b)
    return a.type == b.type and a.text == b.text
end

local function sync_from_history(env, context)
    local curr = snapshot_history(context)
    local curr_len = #curr
    if curr_len == 0 then
        env.prev_history = curr
        return
    end

    local prev = env.prev_history
    local prev_len = #prev
    if prev_len == 0 then
        for i = 1, curr_len do
            append_utf8_chars(env.recent_chars, curr[i].text, MAX_CHARS)
        end
        env.prev_history = curr
        return
    end

    local min_shift = math.max(0, prev_len - curr_len)
    for shift = min_shift, prev_len do
        local m = prev_len - shift
        local exact = true
        for k = 1, m do
            if not records_equal(prev[shift + k], curr[k]) then
                exact = false
                break
            end
        end
        if exact then
            for i = m + 1, curr_len do
                append_utf8_chars(env.recent_chars, curr[i].text, MAX_CHARS)
            end
            env.prev_history = curr
            return
        end

        if m >= 1 then
            local prefix_ok = true
            for k = 1, m - 1 do
                if not records_equal(prev[shift + k], curr[k]) then
                    prefix_ok = false
                    break
                end
            end
            local prev_tail = prev[prev_len]
            local curr_match = curr[m]
            if prefix_ok
                and curr_match.type == prev_tail.type
                and #curr_match.text > #prev_tail.text
                and curr_match.text:sub(1, #prev_tail.text) == prev_tail.text
            then
                append_utf8_chars(env.recent_chars, curr_match.text:sub(#prev_tail.text + 1), MAX_CHARS)
                for i = m + 1, curr_len do
                    append_utf8_chars(env.recent_chars, curr[i].text, MAX_CHARS)
                end
                env.prev_history = curr
                return
            end
        end
    end

    env.prev_history = curr
end

local ASCII_EXTRA_TRIGGERS = {
    [46] = true,  -- .
    [47] = true,  -- /
    [95] = true,  -- _
    [41] = true,  -- )
    [93] = true,  -- ]
    [125] = true, -- }
}

local function is_ascii_period_trigger(ch)
    if not ch or #ch ~= 1 then
        return false
    end
    local b = ch:byte(1)
    if (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) then
        return true
    end
    return ASCII_EXTRA_TRIGGERS[b] == true
end

local function should_use_ascii_period(buf)
    for i = #buf, 1, -1 do
        local ch = buf[i]
        if ch ~= " " then
            return is_ascii_period_trigger(ch)
        end
    end
    return false
end

local CN_CLOSING_CHARS = {
    ["》"] = true,
    ["〉"] = true,
    ["”"] = true,
    ["’"] = true,
    ["）"] = true,
    ["】"] = true,
    ["」"] = true,
    ["』"] = true,
    ["〕"] = true,
}

local function is_cn_dunhao_trigger(ch)
    if not ch then
        return false
    end
    if CN_CLOSING_CHARS[ch] then
        return true
    end
    local cp = utf8_codepoint(ch)
    if not cp then
        return false
    end
    return (cp >= 0x4E00 and cp <= 0x9FFF)
        or (cp >= 0x3400 and cp <= 0x4DBF)
        or (cp >= 0xF900 and cp <= 0xFAFF)
        or (cp >= 0x20000 and cp <= 0x2FA1F)
        or cp == 0x3007
end

local CN_COLON_EXTRA_PUNCT = {
    ["，"] = true,
    ["。"] = true,
    ["、"] = true,
    ["；"] = true,
    ["："] = true,
    ["？"] = true,
    ["！"] = true,
    ["…"] = true,
    ["—"] = true,
    ["～"] = true,
    ["·"] = true,
    ["《"] = true,
    ["〈"] = true,
    ["“"] = true,
    ["‘"] = true,
    ["（"] = true,
    ["【"] = true,
    ["「"] = true,
    ["『"] = true,
    ["〔"] = true,
}

local function is_cn_colon_trigger(ch)
    if not ch then
        return false
    end
    return is_cn_dunhao_trigger(ch) or CN_COLON_EXTRA_PUNCT[ch] == true
end

local function is_colon_key(key, repr)
    if key:release() or key:ctrl() or key:alt() or key:super() then
        return false
    end
    if key.keycode == 58 then
        return true
    end
    return repr == "colon" or repr == "Shift+colon"
end

local SLASH_CMD_BOUNDARY_CHARS = {
    [" "] = true,
    ["\t"] = true,
    ["\n"] = true,
    ["\r"] = true,
    ["，"] = true,
    ["。"] = true,
    ["；"] = true,
    ["："] = true,
    ["？"] = true,
    ["！"] = true,
    ["（"] = true,
    ["【"] = true,
    ["「"] = true,
    ["『"] = true,
    ["“"] = true,
    ["‘"] = true,
    ["《"] = true,
    ["("] = true,
    ["["] = true,
    ["{"] = true,
    ['"'] = true,
    ["'"] = true,
    ["`"] = true,
    ["·"] = true,
    [","] = true,
    [";"] = true,
    ["="] = true,
}

local function is_slash_cmd_boundary(last_ch)
    if last_ch == nil then
        return true
    end
    return SLASH_CMD_BOUNDARY_CHARS[last_ch] == true
end

local SLASH_CMD_EXTRA_BYTES = {
    [43] = true,  -- +
    [45] = true,  -- -
    [46] = true,  -- .
    [47] = true,  -- /
    [58] = true,  -- :
    [61] = true,  -- =
    [64] = true,  -- @
    [95] = true,  -- _
    [126] = true, -- ~
}

local function is_slash_cmd_continue_keycode(kc)
    if not kc then
        return false
    end
    if (kc >= 65 and kc <= 90) or (kc >= 97 and kc <= 122) or (kc >= 48 and kc <= 57) then
        return true
    end
    return SLASH_CMD_EXTRA_BYTES[kc] == true
end

local function has_any_tag(context, tags)
    local comp = context.composition
    if not comp or comp:empty() then
        return false
    end
    local seg = comp:back()
    if not seg then
        return false
    end
    for i = 1, #tags do
        if seg:has_tag(tags[i]) then
            return true
        end
    end
    return false
end

local function has_special_slash_tag(context)
    return has_any_tag(context, SPECIAL_SLASH_TAGS)
end

local function has_special_colon_tag(context)
    return has_any_tag(context, SPECIAL_SLASH_TAGS)
        or has_any_tag(context, SPECIAL_COLON_EXTRA_TAGS)
end

local function clear_flip_flags(env)
    env.last_was_smart_period = false
    env.flip_next_period_to_cn = false
    env.last_was_smart_cn_dunhao = false
    env.flip_next_slash_to_ascii = false
end

function M.init(env)
    env.recent_chars = {}
    env.prev_history = {}
    env.slash_cmd_mode = false
    env.slash_cmd_len = 0
    clear_flip_flags(env)
end

function M.func(key, env)
    if key:release() then
        return kNoop
    end

    local repr = key:repr()
    if MODIFIER_KEYS[repr] then
        return kNoop
    end

    local engine = env.engine
    local context = engine.context
    sync_from_history(env, context)

    if context:is_composing() or context:has_menu() then
        env.slash_cmd_mode = false
        env.slash_cmd_len = 0
        clear_flip_flags(env)
        if repr == "slash"
            and not (key:ctrl() or key:alt() or key:super() or key:shift())
            and not (context:get_option("ascii_mode") or context:get_option("ascii_punct") or context:get_option("full_shape"))
            and not has_special_slash_tag(context)
        then
            local preview = context:get_commit_text()
            local tail = last_utf8_char(preview)
            context:commit()
            if is_cn_dunhao_trigger(tail) then
                env.last_was_smart_cn_dunhao = true
                engine:commit_text("、")
            else
                engine:commit_text("/")
            end
            sync_from_history(env, context)
            return kAccepted
        elseif is_colon_key(key, repr)
            and not (context:get_option("ascii_mode") or context:get_option("ascii_punct") or context:get_option("full_shape"))
            and not has_special_colon_tag(context)
        then
            local preview = context:get_commit_text()
            local tail = last_utf8_char(preview)
            context:commit()
            if tail == nil then
                sync_from_history(env, context)
                tail = env.recent_chars[#env.recent_chars]
            end
            if is_cn_colon_trigger(tail) then
                engine:commit_text("：")
            else
                engine:commit_text(":")
            end
            sync_from_history(env, context)
            return kAccepted
        end
        return kNoop
    end

    local has_mod = key:ctrl() or key:alt() or key:super()
    if has_mod or RESET_KEYS[repr] then
        env.recent_chars = {}
        env.slash_cmd_mode = false
        env.slash_cmd_len = 0
        clear_flip_flags(env)
        return kNoop
    end

    if context:get_option("ascii_mode")
        or context:get_option("ascii_punct")
        or context:get_option("full_shape")
    then
        env.slash_cmd_mode = false
        env.slash_cmd_len = 0
        if repr == "BackSpace" and not key:shift() and #env.recent_chars > 0 then
            env.recent_chars[#env.recent_chars] = nil
        end
        clear_flip_flags(env)
        return kNoop
    end

    if env.slash_cmd_mode then
        clear_flip_flags(env)
        if repr == "BackSpace" and not key:shift() then
            if #env.recent_chars > 0 then
                env.recent_chars[#env.recent_chars] = nil
            end
            env.slash_cmd_len = env.slash_cmd_len - 1
            if env.slash_cmd_len <= 0 then
                env.slash_cmd_mode = false
                env.slash_cmd_len = 0
            end
            return kRejected
        end
        local kp_cmd_char = SLASH_CMD_KEYPAD[repr]
        if kp_cmd_char then
            env.slash_cmd_len = env.slash_cmd_len + 1
            append_utf8_chars(env.recent_chars, kp_cmd_char, MAX_CHARS)
            return kRejected
        end
        local kc = key.keycode
        if is_slash_cmd_continue_keycode(kc) then
            env.slash_cmd_len = env.slash_cmd_len + 1
            -- 直通键不会进入 commit_history，需手动入栈，保证与退格对称
            append_utf8_chars(env.recent_chars, string.char(kc), MAX_CHARS)
            return kRejected
        end
        env.slash_cmd_mode = false
        env.slash_cmd_len = 0
        -- 空格结束命令：空格同样直通到应用，记入前文以保持语境（如 "/plan /review" 连续命令）
        if repr == "space" then
            append_utf8_chars(env.recent_chars, " ", MAX_CHARS)
        end
    end

    if repr == "BackSpace" and not key:shift() then
        if #env.recent_chars > 0 then
            env.recent_chars[#env.recent_chars] = nil
        end
        if env.last_was_smart_period then
            env.last_was_smart_period = false
            env.flip_next_period_to_cn = true
        else
            env.flip_next_period_to_cn = false
        end
        if env.last_was_smart_cn_dunhao then
            env.last_was_smart_cn_dunhao = false
            env.flip_next_slash_to_ascii = true
        else
            env.flip_next_slash_to_ascii = false
        end
        return kNoop
    end

    if repr == "period" and not key:shift() then
        env.last_was_smart_cn_dunhao = false
        env.flip_next_slash_to_ascii = false
        if env.flip_next_period_to_cn then
            env.flip_next_period_to_cn = false
            env.last_was_smart_period = false
            engine:commit_text("。")
            sync_from_history(env, context)
            return kAccepted
        end
        if should_use_ascii_period(env.recent_chars) then
            env.last_was_smart_period = true
            engine:commit_text(".")
            sync_from_history(env, context)
            return kAccepted
        end
        env.last_was_smart_period = false
        return kNoop
    end

    if repr == "slash" and not key:shift() then
        env.last_was_smart_period = false
        env.flip_next_period_to_cn = false
        if env.flip_next_slash_to_ascii then
            env.flip_next_slash_to_ascii = false
            env.last_was_smart_cn_dunhao = false
            return kRejected
        end
        local last_ch = env.recent_chars[#env.recent_chars]
        if is_cn_dunhao_trigger(last_ch) then
            env.last_was_smart_cn_dunhao = true
            engine:commit_text("、")
            sync_from_history(env, context)
            return kAccepted
        end
        env.last_was_smart_cn_dunhao = false
        if is_slash_cmd_boundary(last_ch) then
            env.slash_cmd_mode = true
            env.slash_cmd_len = 1
            -- 直通的 "/" 需入栈，退格时对称弹出
            append_utf8_chars(env.recent_chars, "/", MAX_CHARS)
        end
        return kRejected
    end

    if is_colon_key(key, repr) then
        clear_flip_flags(env)
        local last_ch = env.recent_chars[#env.recent_chars]
        if is_cn_colon_trigger(last_ch) then
            engine:commit_text("：")
        else
            engine:commit_text(":")
        end
        sync_from_history(env, context)
        return kAccepted
    end

    clear_flip_flags(env)

    local kp_char = KEYPAD_ASCII[repr]
    if kp_char then
        append_utf8_chars(env.recent_chars, kp_char, MAX_CHARS)
    end

    return kNoop
end

return M
