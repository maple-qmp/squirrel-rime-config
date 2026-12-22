-- Unit tests for lua/ai_fix_processor.lua first_fix_enabled switch (POLA-100)
-- 开关开启（默认 / 显式 true）：首次单按 Control 调用本地 omlx 模型（与 main 行为一致）；
-- 开关关闭（显式 false）：首次单按 Control 本地模型请求次数为 0，直接触发 reconvert_model。
-- Run: lua tests/ai_fix_processor_test.lua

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
local ai_fix = dofile(REPO_ROOT .. "/lua/ai_fix_processor.lua")

local kAccepted = 1
local KEYCODE_CONTROL_L = 0xffe3
local ACTIVE_KEY = "__rime_ai_fix_active"

local passed = 0
local failed = 0
local failures = {}

local function test(name, fn)
    ai_fix._clear_active_entry()
    local ok, err = pcall(fn)
    ai_fix._clear_active_entry()
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        failures[#failures + 1] = { name = name, err = tostring(err) }
        print("[FAIL] " .. name .. "\n       " .. tostring(err))
    end
end

local function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", msg or "assertion failed", tostring(expected), tostring(actual)), 2)
    end
end

local function truthy(actual, msg)
    if not actual then
        error(msg or "assertion failed: value is nil/false", 2)
    end
end

-- ---------- mocks ----------

local function make_control_key(release)
    return {
        keycode = KEYCODE_CONTROL_L,
        _release = release == true,
        release = function(self) return self._release end,
        repr = function(self)
            if self._release then
                return "Release+Control_L"
            end
            return "Control_L"
        end,
        alt = function() return false end,
        shift = function() return false end,
        super = function() return false end,
        ctrl = function(self) return not self._release end,
    }
end

local function make_seg()
    return {
        start = 0,
        _end = 2,
        has_tag = function(self, tag) return tag == "abc" end,
    }
end

local function make_context()
    local seg = make_seg()
    local comp = {
        empty = function() return false end,
        back = function() return seg end,
    }
    local cand = {
        text = "经历",
        start = 0,
        _end = 2,
        preedit = "jl",
        type = "predicted",
    }
    local ctx = {
        input = "jl",
        composition = comp,
        is_composing = function() return true end,
        get_option = function() return false end,
        get_selected_candidate = function() return cand end,
    }
    return ctx, seg, cand
end

local function make_env(cfg)
    return {
        engine = nil, -- set by caller
        _now_ms_fn = function() return 1000 end,
        _omlx_settings_path = "/nonexistent/omlx-settings.json",
        _user_data_dir = "/nonexistent/user-data-dir",
        _ai_cfg = cfg,
        _ai_cfg_ts = os.time(),
    }
end

local function base_cfg(first_fix_enabled)
    local cfg = {
        enabled = true,
        reconvert_enabled = true,
        control_hold_max_ms = 500,
        polish_enabled = false,
        polish_trigger_key = "Control+Return",
        polish_fallback_trigger_key = "Alt+Return",
        endpoint = "http://127.0.0.1:18088/v1/completions",
        model = "test-model",
        scheme = "quanpin",
    }
    -- 注意：first_fix_enabled == nil 时不写入字段，用于验证「未配置默认开启」的 truthiness 保护
    if first_fix_enabled ~= nil then
        cfg.first_fix_enabled = first_fix_enabled
    end
    return cfg
end

-- 模拟一次完整的 Control 纯单按（keydown + keyup），返回 M.func(keyup) 的返回值
local function tap_control(env)
    local down_ret = ai_fix.func(make_control_key(false), env)
    local up_ret = ai_fix.func(make_control_key(true), env)
    return down_ret, up_ret
end

-- ---------- 行为分支测试 ----------

test("开关关闭：首次单按 Control 本地模型请求次数为 0 且触发 reconvert_model", function()
    local ctx = make_context()
    local env = make_env(base_cfg(false))
    env.engine = { context = ctx }

    local omlx_calls = 0
    env._request_fn = function()
        omlx_calls = omlx_calls + 1
        return nil
    end
    local reconvert_calls = 0
    env._reconvert_batch_request_fn = function(cfg, seg_input, ctx_text, pinyin_clue, rejected_list, rejected_set)
        reconvert_calls = reconvert_calls + 1
        eq(seg_input, "jl", "reconvert seg_input")
        eq(pinyin_clue, "jl", "reconvert pinyin clue")
        truthy(type(rejected_list) == "table" and #rejected_list >= 1, "排除列表应包含原首选候选")
        return { "经理" }
    end

    local _, up_ret = tap_control(env)
    eq(up_ret, kAccepted, "首次单按返回 kAccepted")
    eq(omlx_calls, 0, "首次本地模型（omlx）请求次数")
    eq(reconvert_calls, 1, "reconvert_model 请求次数")
    truthy(env._control_session, "应建立 Control 会话")
    eq(env._control_session.tap_count, 2, "reconvert 成功后 tap_count 递增")
    truthy(_G[ACTIVE_KEY], "应设置置顶候选")
    eq(_G[ACTIVE_KEY].text, "经理", "置顶候选文本")
    eq(_G[ACTIVE_KEY].label, "✦AI·换", "置顶候选标签")
end)

test("开关关闭：同一输入段第 2 次单按继续走 reconvert（双击 Control 不受影响）", function()
    local ctx = make_context()
    local env = make_env(base_cfg(false))
    env.engine = { context = ctx }

    env._request_fn = function() return nil end
    local reconvert_calls = 0
    env._reconvert_batch_request_fn = function()
        reconvert_calls = reconvert_calls + 1
        if reconvert_calls == 1 then
            return { "经理" }
        end
        return { "精力" }
    end

    tap_control(env)
    eq(reconvert_calls, 1, "第 1 次单按 reconvert 请求")
    tap_control(env)
    eq(reconvert_calls, 2, "第 2 次单按继续 reconvert 请求")
    eq(_G[ACTIVE_KEY].text, "精力", "第 2 次置顶候选文本")
end)

test("开关显式 true：首次单按 Control 调用本地模型且不触发 reconvert", function()
    local ctx = make_context()
    local env = make_env(base_cfg(true))
    env.engine = { context = ctx }

    local omlx_calls = 0
    env._request_fn = function(cfg, prompt)
        omlx_calls = omlx_calls + 1
        truthy(type(prompt) == "string" and #prompt > 0, "本地模型 prompt 非空")
        return nil
    end
    local reconvert_calls = 0
    env._reconvert_batch_request_fn = function()
        reconvert_calls = reconvert_calls + 1
        return {}
    end

    local _, up_ret = tap_control(env)
    eq(up_ret, kAccepted, "首次单按返回 kAccepted")
    eq(omlx_calls, 1, "首次本地模型（omlx）请求次数")
    eq(reconvert_calls, 0, "reconvert_model 请求次数")
    truthy(env._control_session, "应建立 Control 会话")
    eq(env._control_session.tap_count, 1, "会话 tap_count 为 1")
end)

test("开关未配置（nil）：默认保持开启，首次单按调用本地模型", function()
    local ctx = make_context()
    local env = make_env(base_cfg(nil))
    env.engine = { context = ctx }

    local omlx_calls = 0
    env._request_fn = function()
        omlx_calls = omlx_calls + 1
        return nil
    end
    local reconvert_calls = 0
    env._reconvert_batch_request_fn = function()
        reconvert_calls = reconvert_calls + 1
        return {}
    end

    tap_control(env)
    eq(omlx_calls, 1, "未配置时首次本地模型请求次数（默认开启）")
    eq(reconvert_calls, 0, "未配置时不应触发 reconvert")
end)

test("开关关闭且 reconvert_enabled=false：首次单按仍直接调用 reconvert 路径", function()
    local ctx = make_context()
    local cfg = base_cfg(false)
    cfg.reconvert_enabled = false
    local env = make_env(cfg)
    env.engine = { context = ctx }

    local omlx_calls = 0
    env._request_fn = function()
        omlx_calls = omlx_calls + 1
        return nil
    end
    local reconvert_calls = 0
    env._reconvert_batch_request_fn = function()
        reconvert_calls = reconvert_calls + 1
        return { "经理" }
    end

    local _, up_ret = tap_control(env)
    eq(up_ret, kAccepted, "首次单按返回 kAccepted")
    eq(omlx_calls, 0, "本地模型请求次数为 0")
    eq(reconvert_calls, 1, "按需求语义仍直调 reconvert_model")
end)

-- ---------- 配置解析测试 ----------

local function make_tmpdir()
    local f = io.popen("mktemp -d")
    local dir = f:read("*l")
    f:close()
    return dir
end

local function write_file(path, content)
    local f = io.open(path, "w")
    f:write(content)
    f:close()
end

test("配置默认值：first_fix_enabled 默认开启（true）", function()
    local cfg = ai_fix._load_runtime_config({
        _omlx_settings_path = "/nonexistent/omlx-settings.json",
        _user_data_dir = make_tmpdir(),
    }, true)
    eq(cfg.first_fix_enabled, true, "first_fix_enabled 默认值")
    eq(ai_fix._DEFAULT_FIRST_FIX_ENABLED, true, "DEFAULT_FIRST_FIX_ENABLED 常量")
end)

test("Schema 配置层：ai_fix/first_fix_enabled=false 正确解析为关闭", function()
    local sc = {
        get_bool = function(self, key)
            if key == "ai_fix/first_fix_enabled" then
                return false
            end
            return nil
        end,
    }
    local cfg = ai_fix._load_runtime_config({
        _omlx_settings_path = "/nonexistent/omlx-settings.json",
        _user_data_dir = make_tmpdir(),
        engine = { schema = { config = sc } },
    }, true)
    eq(cfg.first_fix_enabled, false, "schema 层显式 false")
end)

test("私有配置层：ai_fix_private.json 中 first_fix_enabled=false 正确解析（布尔而非字符串回退）", function()
    local dir = make_tmpdir()
    write_file(dir .. "/ai_fix_private.json", '{"first_fix_enabled": false}')
    local cfg = ai_fix._load_runtime_config({
        _omlx_settings_path = "/nonexistent/omlx-settings.json",
        _user_data_dir = dir,
    }, true)
    eq(cfg.first_fix_enabled, false, "私有文件显式 false 应保持 false，不得回退默认 true")
end)

test("配置优先级：私有配置 true 覆盖 schema false", function()
    local sc = {
        get_bool = function(self, key)
            if key == "ai_fix/first_fix_enabled" then
                return false
            end
            return nil
        end,
    }
    local dir = make_tmpdir()
    write_file(dir .. "/ai_fix_private.json", '{"first_fix_enabled": true}')
    local cfg = ai_fix._load_runtime_config({
        _omlx_settings_path = "/nonexistent/omlx-settings.json",
        _user_data_dir = dir,
        engine = { schema = { config = sc } },
    }, true)
    eq(cfg.first_fix_enabled, true, "私有配置优先级高于 schema")
end)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then
    for _, f in ipairs(failures) do
        print("  FAIL: " .. f.name .. " -- " .. f.err)
    end
    os.exit(1)
end
