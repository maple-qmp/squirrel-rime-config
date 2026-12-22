-- Unit and simulation tests for lua/smart_punct.lua (POLA-99: smart colon)
-- Run: lua tests/smart_punct_test.lua

local function resolve_repo_root()
    local info = debug.getinfo(1, "S")
    local src = info and info.source or ""
    if src:sub(1, 1) == "@" then
        src = src:sub(2)
    end
    local dir = src:match("^(.*)/tests/[^/]+$")
    if dir and #dir > 0 then
        return dir
    end
    return "."
end

local REPO_ROOT = resolve_repo_root()
local smart_punct = dofile(REPO_ROOT .. "/lua/smart_punct.lua")

local kRejected = 0
local kAccepted = 1
local kNoop = 2

local passed = 0
local failed = 0
local failures = {}

local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%s: expected %q, got %q", msg or "assertion failed", tostring(expected), tostring(actual)), 2)
    end
end

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        failures[#failures + 1] = { name = name, err = tostring(err) }
        print("[FAIL] " .. name .. "\n       " .. tostring(err))
    end
end

local function make_key(repr, opts)
    opts = opts or {}
    local key = {
        _base_repr = repr,
        _raw_repr = opts.raw_repr,
        _release = opts.release == true,
        _ctrl = opts.ctrl == true,
        _alt = opts.alt == true,
        _super = opts.super == true,
        _shift = opts.shift == true,
        _lock = opts.lock == true,
        keycode = nil,
    }
    if opts.keycode == false then
        key.keycode = nil
    elseif opts.keycode ~= nil then
        key.keycode = opts.keycode
    elseif #repr == 1 then
        key.keycode = repr:byte(1)
    elseif repr == "colon" then
        key.keycode = string.byte(":")
    elseif repr == "slash" then
        key.keycode = string.byte("/")
    elseif repr == "period" then
        key.keycode = string.byte(".")
    elseif repr == "semicolon" then
        key.keycode = string.byte(";")
    elseif repr == "space" then
        key.keycode = string.byte(" ")
    end
    function key:release() return self._release end
    function key:repr()
        if self._raw_repr ~= nil then
            return self._raw_repr
        end
        -- Mirror librime 1.16.0 KeyEvent::repr() modifier order
        local parts = {}
        if self._shift then parts[#parts + 1] = "Shift" end
        if self._lock then parts[#parts + 1] = "Lock" end
        if self._ctrl then parts[#parts + 1] = "Control" end
        if self._alt then parts[#parts + 1] = "Alt" end
        if self._super then parts[#parts + 1] = "Super" end
        if self._release then parts[#parts + 1] = "Release" end
        parts[#parts + 1] = self._base_repr
        return table.concat(parts, "+")
    end
    function key:ctrl() return self._ctrl end
    function key:alt() return self._alt end
    function key:super() return self._super end
    function key:shift() return self._shift end
    return key
end

local function make_harness(opts)
    opts = opts or {}
    local history_records = {}
    local emitted = {}
    local context_committed = {}
    local options = {
        ascii_mode = opts.ascii_mode == true,
        ascii_punct = opts.ascii_punct == true,
        full_shape = opts.full_shape == true,
    }
    local state = {
        composing = opts.composing == true,
        has_menu = opts.has_menu == true,
        preview = opts.preview or "",
        tags = {},
    }
    if opts.tags then
        for i = 1, #opts.tags do
            state.tags[opts.tags[i]] = true
        end
    end

    local commit_history = {}
    function commit_history:empty()
        return #history_records == 0
    end
    function commit_history:to_table()
        local copy = {}
        for i = 1, #history_records do
            copy[i] = { type = history_records[i].type, text = history_records[i].text }
        end
        return copy
    end

    local composition = {}
    function composition:empty()
        return not (state.composing or state.has_menu)
    end
    function composition:back()
        if not (state.composing or state.has_menu) then
            return nil
        end
        return {
            has_tag = function(_, tag)
                return state.tags[tag] == true
            end,
        }
    end

    local context = {
        commit_history = commit_history,
        composition = composition,
    }
    function context:is_composing() return state.composing end
    function context:has_menu() return state.has_menu end
    function context:get_commit_text() return state.preview end
    function context:commit()
        local text = state.preview
        if #text > 0 then
            context_committed[#context_committed + 1] = text
            history_records[#history_records + 1] = { type = "phrase", text = text }
        end
        state.composing = false
        state.has_menu = false
        state.preview = ""
        state.tags = {}
    end
    function context:get_option(name) return options[name] == true end

    local engine = { context = context }
    function engine:commit_text(text)
        emitted[#emitted + 1] = text
        history_records[#history_records + 1] = { type = "raw", text = text }
    end

    local env = { engine = engine }
    smart_punct.init(env)

    local h = {
        env = env,
        engine = engine,
        context = context,
        emitted = emitted,
        context_committed = context_committed,
        history = history_records,
        options = options,
        state = state,
    }

    function h:press(repr, key_opts)
        return smart_punct.func(make_key(repr, key_opts), self.env)
    end

    function h:seed_commit(text, rec_type)
        history_records[#history_records + 1] = { type = rec_type or "phrase", text = text }
        -- Trigger sync_from_history via a benign Shift_L press is a noop, so press an unrelated dummy char or sync on next real key
    end

    function h:clear_emitted()
        for i = #emitted, 1, -1 do emitted[i] = nil end
        for i = #context_committed, 1, -1 do context_committed[i] = nil end
    end

    function h:set_composing(preview, tags, only_menu)
        state.composing = not only_menu
        state.has_menu = true
        state.preview = preview or ""
        state.tags = {}
        if tags then
            for i = 1, #tags do
                state.tags[tags[i]] = true
            end
        end
    end

    function h:last_emitted()
        return emitted[#emitted]
    end

    function h:emitted_joined()
        return table.concat(emitted, "")
    end

    return h
end

-- Helper: commit a phrase into history and ensure env.recent_chars is synced
local function make_with_context(text)
    local h = make_harness()
    if text and #text > 0 then
        h:seed_commit(text)
        -- Press a benign non-modifier non-reset key ("a") won't fit; instead push directly and rely on func syncing.
        -- Verify sync happens naturally on the very next key press (including colon/Escape/BackSpace).
    end
    return h
end

-- 1. Empty buffer (line start)
test("empty buffer colon with shift=true commits half-width ':'", function()
    local h = make_harness()
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "return code")
    eq(h:emitted_joined(), ":", "emitted text")
end)

test("empty buffer colon with shift=false commits half-width ':'", function()
    local h = make_harness()
    local res = h:press("colon", { shift = false })
    eq(res, kAccepted, "return code")
    eq(h:emitted_joined(), ":", "emitted text")
end)

-- 2. After RESET_KEYS (Escape, Return, Tab, Left, KP_Enter)
for _, reset_key in ipairs({ "Escape", "Return", "Tab", "Left", "KP_Enter" }) do
    test("after Chinese + " .. reset_key .. " then colon commits ':'", function()
        local h = make_with_context("注意")
        local r1 = h:press(reset_key)
        eq(r1, kNoop, reset_key .. " return code")
        local r2 = h:press("colon", { shift = true })
        eq(r2, kAccepted, "colon return code")
        eq(h:emitted_joined(), ":", "colon emitted text")
    end)
end

-- 3. After English, digits, ASCII symbols, and spaces
for _, case in ipairs({
    { label = "lowercase word 'foo'", text = "foo" },
    { label = "uppercase word 'HTTP'", text = "HTTP" },
    { label = "digits '12'", text = "12" },
    { label = "closing paren ')'", text = ")" },
    { label = "underscore '_'", text = "_" },
    { label = "slash '/'", text = "/" },
    { label = "colon ':'", text = ":" },
    { label = "trailing space after Chinese '注意 '", text = "注意 " },
}) do
    test("after " .. case.label .. " colon commits ':'", function()
        local h = make_with_context(case.text)
        local res = h:press("colon", { shift = true })
        eq(res, kAccepted, "return code")
        eq(h:emitted_joined(), ":", "emitted text")
    end)
end

test("C++ double colon sequence std:: commits two half-width colons", function()
    local h = make_with_context("std")
    eq(h:press("colon", { shift = true }), kAccepted, "first colon return code")
    eq(h:press("colon", { shift = true }), kAccepted, "second colon return code")
    eq(h:emitted_joined(), "::", "emitted text")
end)

-- 4. After Chinese characters and common Chinese punctuation
for _, case in ipairs({
    { label = "Chinese word '注意'", text = "注意" },
    { label = "CJK ideographic zero '〇'", text = "〇" },
    { label = "CJK Extension B '𠀀'", text = "𠀀" },
    { label = "book title close '《红楼梦》'", text = "《红楼梦》" },
    { label = "CN paren close '（注）'", text = "（注）" },
    { label = "CN corner bracket close '「提示」'", text = "「提示」" },
    { label = "CN right double quote '”'", text = "”" },
    { label = "CN comma '你好，'", text = "你好，" },
    { label = "CN period '完了。'", text = "完了。" },
    { label = "CN question '什么？'", text = "什么？" },
    { label = "CN exclaim '注意！'", text = "注意！" },
    { label = "CN semicolon '其一；'", text = "其一；" },
    { label = "CN colon '注意：'", text = "注意：" },
    { label = "CN dunhao '苹果、'", text = "苹果、" },
    { label = "CN ellipsis '省略…'", text = "省略…" },
    { label = "CN dash '说明—'", text = "说明—" },
}) do
    test("after " .. case.label .. " colon commits full-width '：'", function()
        local h = make_with_context(case.text)
        local res = h:press("colon", { shift = true })
        eq(res, kAccepted, "return code")
        eq(h:emitted_joined(), "：", "emitted text")
    end)
end

-- 5. Realistic Shift_L press before Shift+; (colon)
test("Chinese + Shift_L + colon(shift=true) keeps context and commits '：'", function()
    local h = make_with_context("注意")
    eq(h:press("Shift_L", { shift = false }), kNoop, "Shift_L return code")
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "colon return code")
    eq(h:emitted_joined(), "：", "emitted text")
end)

-- 6. Composing / menu state compatibility
test("composing Chinese preview on empty buffer commits preview + '：'", function()
    local h = make_harness()
    h:set_composing("注意")
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "return code")
    eq(table.concat(h.context_committed, ""), "注意", "committed preview")
    eq(h:emitted_joined(), "：", "emitted colon")
end)

test("composing English preview commits preview + ':'", function()
    local h = make_harness()
    h:set_composing("foo")
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "return code")
    eq(table.concat(h.context_committed, ""), "foo", "committed preview")
    eq(h:emitted_joined(), ":", "emitted colon")
end)

test("composing mixed '版本2' commits preview + ':'", function()
    local h = make_harness()
    h:set_composing("版本2")
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "return code")
    eq(table.concat(h.context_committed, ""), "版本2", "committed preview")
    eq(h:emitted_joined(), ":", "emitted colon")
end)

test("composing mixed 'foo注意' commits preview + '：'", function()
    local h = make_harness()
    h:set_composing("foo注意")
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "return code")
    eq(table.concat(h.context_committed, ""), "foo注意", "committed preview")
    eq(h:emitted_joined(), "：", "emitted colon")
end)

test("has_menu only with Chinese preview commits preview + '：'", function()
    local h = make_harness()
    h:set_composing("提示", nil, true)
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "return code")
    eq(table.concat(h.context_committed, ""), "提示", "committed preview")
    eq(h:emitted_joined(), "：", "emitted colon")
end)

test("composing empty preview falls back to recent_chars context", function()
    local h = make_with_context("注意")
    h:set_composing("")
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "return code")
    eq(h:emitted_joined(), "：", "emitted colon")
end)

for _, mod in ipairs({ "ctrl", "alt", "super" }) do
    test("composing colon with " .. mod .. "=true returns kNoop", function()
        local h = make_harness()
        h:set_composing("注意")
        local opts = { shift = true }
        opts[mod] = true
        local res = h:press("colon", opts)
        eq(res, kNoop, "return code")
        eq(table.concat(h.context_committed, ""), "", "should not commit preview")
        eq(h:emitted_joined(), "", "should not emit")
    end)
end

for _, tag in ipairs({
    "url",
    "calculator",
    "email",
    "punct",
    "radical_lookup",
    "unicode",
    "number",
    "gregorian_to_lunar",
    "underscore",
    "en_lookup",
}) do
    test("composing colon with special tag '" .. tag .. "' returns kNoop", function()
        local h = make_harness()
        h:set_composing("test", { tag })
        local res = h:press("colon", { shift = true })
        eq(res, kNoop, "return code")
        eq(table.concat(h.context_committed, ""), "", "should not commit preview")
        eq(h:emitted_joined(), "", "should not emit")
    end)
end

-- 7. Mode passthrough (ascii_mode, ascii_punct, full_shape)
for _, opt in ipairs({ "ascii_mode", "ascii_punct", "full_shape" }) do
    test("non-composing " .. opt .. "=true passes colon through as kNoop", function()
        local h = make_with_context("注意")
        h.options[opt] = true
        local res = h:press("colon", { shift = true })
        eq(res, kNoop, "return code")
        eq(h:emitted_joined(), "", "should not emit")
    end)

    test("composing " .. opt .. "=true passes colon through as kNoop", function()
        local h = make_harness()
        h.options[opt] = true
        h:set_composing("注意")
        local res = h:press("colon", { shift = true })
        eq(res, kNoop, "return code")
        eq(table.concat(h.context_committed, ""), "", "should not commit preview")
        eq(h:emitted_joined(), "", "should not emit")
    end)
end

-- 8. Release and non-composing modifier guards
test("key release on colon returns kNoop", function()
    local h = make_with_context("注意")
    local res = h:press("colon", { shift = true, release = true })
    eq(res, kNoop, "return code")
    eq(h:emitted_joined(), "", "should not emit")
end)

for _, mod in ipairs({ "ctrl", "alt", "super" }) do
    test("non-composing colon with " .. mod .. "=true returns kNoop and resets context", function()
        local h = make_with_context("注意")
        local opts = { shift = true }
        opts[mod] = true
        eq(h:press("colon", opts), kNoop, "mod colon return code")
        eq(h:emitted_joined(), "", "should not emit on mod colon")
        -- After reset, next plain colon behaves like line start -> ':'
        eq(h:press("colon", { shift = true }), kAccepted, "next colon return code")
        eq(h:emitted_joined(), ":", "next colon after reset")
    end)
end

-- 9. BackSpace interaction
test("BackSpace popping trailing ASCII letter restores Chinese context for colon", function()
    local h = make_with_context("注意a")
    eq(h:press("BackSpace"), kNoop, "BackSpace return code")
    local res = h:press("colon", { shift = true })
    eq(res, kAccepted, "colon return code")
    eq(h:emitted_joined(), "：", "emitted text")
end)

test("empty buffer colon then BackSpace then colon still outputs ':'", function()
    local h = make_harness()
    eq(h:press("colon", { shift = true }), kAccepted, "first colon")
    eq(h:press("BackSpace"), kNoop, "BackSpace")
    eq(h:press("colon", { shift = true }), kAccepted, "second colon")
    eq(h:emitted_joined(), "::", "emitted text")
end)

test("colon clears period flip_next_period_to_cn flag", function()
    local h = make_with_context("foo")
    eq(h:press("period"), kAccepted, "first period")
    eq(h:last_emitted(), ".", "first period emitted '.'")
    eq(h:press("BackSpace"), kNoop, "BackSpace")
    eq(h:press("colon", { shift = true }), kAccepted, "colon after BackSpace")
    eq(h:last_emitted(), ":", "colon emitted ':'")
    h:seed_commit("foo")
    eq(h:press("period"), kAccepted, "period after colon")
    eq(h:last_emitted(), ".", "should use ASCII '.' because flip flag was cleared")
end)

-- 10. Regressions: period, slash, AI slash command, semicolon
test("regression: period after English outputs '.'", function()
    local h = make_with_context("foo")
    eq(h:press("period"), kAccepted, "return code")
    eq(h:emitted_joined(), ".", "emitted text")
end)

test("regression: period after Chinese returns kNoop", function()
    local h = make_with_context("注意")
    eq(h:press("period"), kNoop, "return code")
    eq(h:emitted_joined(), "", "should not emit")
end)

test("regression: period after English + BackSpace flips next period to '。'", function()
    local h = make_with_context("foo")
    eq(h:press("period"), kAccepted, "first period")
    eq(h:last_emitted(), ".", "first emitted '.'")
    eq(h:press("BackSpace"), kNoop, "BackSpace")
    eq(h:press("period"), kAccepted, "flipped period")
    eq(h:last_emitted(), "。", "flipped emitted '。'")
end)

test("regression: slash after Chinese outputs '、'", function()
    local h = make_with_context("注意")
    eq(h:press("slash"), kAccepted, "return code")
    eq(h:emitted_joined(), "、", "emitted text")
end)

test("regression: composing Chinese + slash commits preview + '、'", function()
    local h = make_harness()
    h:set_composing("注意")
    eq(h:press("slash"), kAccepted, "return code")
    eq(table.concat(h.context_committed, ""), "注意", "committed preview")
    eq(h:emitted_joined(), "、", "emitted dunhao")
end)

test("regression: slash command /mcp:tool keeps colon in slash_cmd_mode as kRejected", function()
    local h = make_harness()
    eq(h:press("slash"), kRejected, "initial slash")
    eq(h:press("m", { keycode = string.byte("m") }), kRejected, "m")
    eq(h:press("c", { keycode = string.byte("c") }), kRejected, "c")
    eq(h:press("p", { keycode = string.byte("p") }), kRejected, "p")
    eq(h:press("colon", { shift = true, keycode = 58 }), kRejected, "colon inside slash command")
    eq(h:press("t", { keycode = string.byte("t") }), kRejected, "t")
    eq(h:emitted_joined(), "", "should pass through without committing")
end)

test("regression: semicolon returns kNoop (preserves en_lookup / ; prefix)", function()
    local h = make_with_context("注意")
    eq(h:press("semicolon"), kNoop, "return code")
    eq(h:emitted_joined(), "", "should not emit")
end)

-- 11. Real librime KeyEvent protocol compatibility & extra boundaries
test("make_key formats Shift+colon like real librime", function()
    eq(make_key("colon", { shift = true }):repr(), "Shift+colon", "Shift+colon repr")
    eq(make_key("colon", { shift = true, lock = true }):repr(), "Shift+Lock+colon", "Shift+Lock+colon repr")
    eq(make_key("colon", { shift = true, ctrl = true }):repr(), "Shift+Control+colon", "Shift+Control+colon repr")
    eq(make_key("colon", { shift = true, release = true }):repr(), "Shift+Release+colon", "Shift+Release+colon repr")
    eq(make_key("semicolon", { shift = true }):repr(), "Shift+semicolon", "Shift+semicolon repr")
end)

test("Shift+Lock+colon (CapsLock) on empty buffer commits ':'", function()
    local h = make_harness()
    local res = h:press("colon", { shift = true, lock = true })
    eq(res, kAccepted, "return code")
    eq(h:emitted_joined(), ":", "emitted text")
end)

test("Shift+Lock+colon (CapsLock) after Chinese commits '：'", function()
    local h = make_with_context("注意")
    local res = h:press("colon", { shift = true, lock = true })
    eq(res, kAccepted, "return code")
    eq(h:emitted_joined(), "：", "emitted text")
end)

test("Shift+Lock+colon (CapsLock) composing Chinese commits preview + '：'", function()
    local h = make_harness()
    h:set_composing("注意")
    local res = h:press("colon", { shift = true, lock = true })
    eq(res, kAccepted, "return code")
    eq(table.concat(h.context_committed, ""), "注意", "committed preview")
    eq(h:emitted_joined(), "：", "emitted colon")
end)

test("keycode=nil fallback matches repr 'colon'", function()
    local h = make_with_context("注意")
    local res = h:press("colon", { shift = false, keycode = false })
    eq(res, kAccepted, "return code")
    eq(h:emitted_joined(), "：", "emitted text")
end)

test("keycode=nil fallback matches repr 'Shift+colon'", function()
    local h = make_harness()
    local res = h:press("colon", { shift = true, keycode = false })
    eq(res, kAccepted, "return code")
    eq(h:emitted_joined(), ":", "emitted text")
end)

test("Shift+semicolon (keycode=59) does NOT trigger smart colon", function()
    local h = make_with_context("注意")
    local res = h:press("semicolon", { shift = true, keycode = 59 })
    eq(res, kNoop, "return code")
    eq(h:emitted_joined(), "", "should not emit")
end)

for _, case in ipairs({
    { label = "emoji '😀'", text = "😀" },
    { label = "Japanese hiragana 'あ'", text = "あ" },
    { label = "accented Latin 'é'", text = "é" },
}) do
    test("after non-ASCII non-CJK " .. case.label .. " colon commits ':'", function()
        local h = make_with_context(case.text)
        local res = h:press("colon", { shift = true })
        eq(res, kAccepted, "return code")
        eq(h:emitted_joined(), ":", "emitted text")
    end)
end

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then
    os.exit(1)
end
