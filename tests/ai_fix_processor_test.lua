-- Unit tests for lua/ai_fix_processor.lua first_fix_enabled switch (POLA-100)
-- 开关开启（默认 / 显式 true）：首次单按 Control 调用本地 omlx 模型（与 main 行为一致）；
-- 开关关闭（显式 false）：首次单按 Control 本地模型请求次数为 0，直接触发 reconvert_model；
-- 双 false（first_fix_enabled=false 且 reconvert_enabled=false）：换候选整体禁用，不重建/覆盖会话，本地与 reconvert 请求次数均为 0。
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
local kNoop = 2
local KEYCODE_CONTROL_L = 0xffe3
local KEYCODE_CONTROL_R = 0xffe4
local KEYCODE_RETURN = 0xff0d
local ACTIVE_KEY = "__rime_ai_fix_active"

local orig_getenv = os.getenv
local orig_popen = io.popen
local active_tmpdirs = {}

local function shell_quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function install_env_filter(overrides)
    os.getenv = function(key)
        if type(key) == "string" and key:sub(1, 12) == "RIME_AI_FIX_" then
            if overrides then
                return overrides[key]
            end
            return nil
        end
        return orig_getenv(key)
    end
end

local function with_env(overrides, fn)
    local prev = os.getenv
    install_env_filter(overrides)
    local ok, err = pcall(fn)
    os.getenv = prev
    if not ok then
        error(err, 0)
    end
end

local function with_popen_spy(fn)
    local prev = io.popen
    local calls = 0
    io.popen = function(cmd, mode)
        calls = calls + 1
        error("unexpected io.popen call: " .. tostring(cmd))
    end
    local ok, res = pcall(fn, function() return calls end)
    io.popen = prev
    if not ok then
        error(res, 0)
    end
    return calls, res
end

local function make_tmpdir()
    local f = orig_popen('mktemp -d "${TMPDIR:-/tmp}/rime_aifix_test.XXXXXX"')
    local dir = f and f:read("*l") or nil
    if f then
        f:close()
    end
    if not dir or #dir == 0 then
        error("failed to create temp directory", 2)
    end
    active_tmpdirs[#active_tmpdirs + 1] = dir
    return dir
end

local function cleanup_tmpdirs()
    for _, dir in ipairs(active_tmpdirs) do
        if type(dir) == "string" and dir:find("rime_aifix_test%.", 1) then
            os.execute("rm -rf " .. shell_quote(dir))
        end
    end
    active_tmpdirs = {}
end

local function write_file(path, content)
    local f = io.open(path, "w")
    f:write(content)
    f:close()
end

local passed = 0
local failed = 0
local failures = {}

local function test(name, fn)
    ai_fix._clear_active_entry()
    active_tmpdirs = {}
    install_env_filter(nil)
    local ok, err = pcall(fn)
    os.getenv = orig_getenv
    io.popen = orig_popen
    cleanup_tmpdirs()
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

local function list_contains(list, target)
    if type(list) ~= "table" then
        return false
    end
    for _, item in ipairs(list) do
        if item == target then
            return true
        end
    end
    return false
end

-- ---------- mocks ----------

local function make_control_key(release, right)
    local kc = right and KEYCODE_CONTROL_R or KEYCODE_CONTROL_L
    local name = right and "Control_R" or "Control_L"
    return {
        keycode = kc,
        _release = release == true,
        release = function(self) return self._release end,
        repr = function(self)
            if self._release then
                return "Release+" .. name
            end
            return name
        end,
        alt = function() return false end,
        shift = function() return false end,
        super = function() return false end,
        ctrl = function(self) return not self._release end,
    }
end

local function make_return_key(mod)
    local is_ctrl = mod == "ctrl"
    local is_alt = mod == "alt"
    return {
        keycode = KEYCODE_RETURN,
        release = function() return false end,
        repr = function()
            if is_ctrl then
                return "Control+Return"
            elseif is_alt then
                return "Alt+Return"
            end
            return "Return"
        end,
        alt = function() return is_alt end,
        shift = function() return false end,
        super = function() return false end,
        ctrl = function() return is_ctrl end,
    }
end

local function make_seg(input_len, menu_candidates)
    local seg = {
        start = 0,
        _end = input_len or 2,
        has_tag = function(self, tag) return tag == "abc" end,
    }
    if menu_candidates then
        seg.menu = {
            candidate_count = function() return #menu_candidates end,
            get_candidate_at = function(self, idx) return menu_candidates[idx + 1] end,
        }
    end
    return seg
end

local function make_context(opts)
    opts = opts or {}
    local input = opts.input or "jl"
    local text = opts.text or "经历"
    local preedit = opts.preedit or input
    local cand_type = opts.cand_type or "predicted"
    local seg = make_seg(#input, opts.menu_candidates)
    local comp = {
        empty = function() return false end,
        back = function() return seg end,
    }
    local cand = {
        text = text,
        start = 0,
        _end = #input,
        preedit = preedit,
        type = cand_type,
    }
    local ctx = {
        input = input,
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
        reconvert_endpoint = "http://127.0.0.1:8080/v1/chat/completions",
        reconvert_model = "codebuddy/deepseek-v4.1-flash",
        control_hold_max_ms = 500,
        polish_enabled = false,
        polish_trigger_key = "Control+Return",
        polish_fallback_trigger_key = "Alt+Return",
        polish_endpoint = "http://127.0.0.1:8080/v1/chat/completions",
        polish_model = "codebuddy/deepseek-v4.1-flash",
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

local function make_schema_config(first_fix_enabled)
    return {
        get_bool = function(self, key)
            if key == "ai_fix/first_fix_enabled" then
                return first_fix_enabled
            end
            return nil
        end,
    }
end

-- 模拟一次完整的 Control 纯单按（keydown + keyup），返回 M.func(keyup) 的返回值
local function tap_control(env, right)
    local down_ret = ai_fix.func(make_control_key(false, right), env)
    local up_ret = ai_fix.func(make_control_key(true, right), env)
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

test("双 false（方案 A）：走真实 request_reconvert_batch 整体禁用且不覆盖已有会话", function()
    local ctx, seg, cand = make_context({
        input = "jingli",
        text = "经历",
        preedit = "jingli",
    })
    local cfg = base_cfg(false)
    cfg.reconvert_enabled = false
    local env = make_env(cfg)
    env.engine = { context = ctx }
    -- 不 mock env._reconvert_batch_request_fn，验证真实 request_reconvert_batch 守卫路径

    local omlx_calls = 0
    env._request_fn = function()
        omlx_calls = omlx_calls + 1
        return nil
    end

    -- 1. 直接调用真实 request_reconvert_batch
    local popen_calls_1 = with_popen_spy(function()
        local res, err = ai_fix._request_reconvert_batch(cfg, "jingli", "", "jingli", { "经历" }, { ["经历"] = true })
        eq(res, nil, "request_reconvert_batch 返回 nil")
        eq(err, "reconvert disabled", "request_reconvert_batch 错误信息")
    end)
    eq(popen_calls_1, 0, "真实 request_reconvert_batch 不应发起网络进程调用")

    -- 2. 直接调用 handle_first_reconvert：不建会话且返回 reconvert disabled
    local popen_calls_2 = with_popen_spy(function()
        local res, err = ai_fix._handle_first_reconvert(env, cfg, ctx, ctx.composition, seg, "jingli", "jingli", cand)
        eq(res, nil, "handle_first_reconvert 返回 nil")
        eq(err, "reconvert disabled", "handle_first_reconvert 错误信息")
    end)
    eq(popen_calls_2, 0, "handle_first_reconvert 不应发起网络进程调用")
    eq(omlx_calls, 0, "handle_first_reconvert 本地模型请求次数为 0")
    eq(env._control_session, nil, "双 false 下不应创建会话")

    -- 3. 端到端首次单按 Control
    local popen_calls_3 = with_popen_spy(function()
        local _, up_ret = tap_control(env)
        eq(up_ret, kNoop, "双 false 首次单按返回 kNoop")
    end)
    eq(popen_calls_3, 0, "首次单按 reconvert_model 请求次数为 0")
    eq(omlx_calls, 0, "首次单按本地模型请求次数为 0")
    eq(env._control_session, nil, "首次单按不应创建会话")
    eq(_G[ACTIVE_KEY], nil, "首次单按不应设置置顶候选")

    -- 4. 已有会话（exhausted=true, tap_count=2）时再次单按与直接调用 handle_first_reconvert，不覆盖既有会话
    local existing_session = {
        input = "jingli",
        seg_start = 0,
        seg_end = 6,
        tap_count = 2,
        exhausted = true,
        rejected = { "经历" },
        rejected_set = { ["经历"] = true },
    }
    env._control_session = existing_session
    local popen_calls_4 = with_popen_spy(function()
        local _, up_ret = tap_control(env)
        eq(up_ret, kNoop, "双 false 第 2 次单按返回 kNoop")
        local res, err = ai_fix._handle_first_reconvert(env, cfg, ctx, ctx.composition, seg, "jingli", "jingli", cand)
        eq(res, nil, "已有会话下 handle_first_reconvert 返回 nil")
        eq(err, "reconvert disabled", "已有会话下 handle_first_reconvert 错误信息")
    end)
    eq(popen_calls_4, 0, "已有会话下不应发起网络进程调用")
    eq(omlx_calls, 0, "已有会话下本地模型请求次数为 0")
    eq(env._control_session, existing_session, "不得重建覆盖既有会话对象")
    eq(env._control_session.tap_count, 2, "既有会话 tap_count 保持为 2")
    eq(env._control_session.exhausted, true, "既有会话 exhausted 保持为 true")
end)

-- ---------- 边界回归测试 ----------

test("边界回归：全拼（非简拼）输入返回不足 5 个后第 2、3 次单按耗尽短路", function()
    local ctx = make_context({
        input = "jingli",
        text = "经历",
        preedit = "jingli",
    })
    local env = make_env(base_cfg(false))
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

    local _, r1 = tap_control(env)
    eq(r1, kAccepted, "第 1 次单按返回 kAccepted")
    eq(omlx_calls, 0, "本地模型请求次数为 0")
    eq(reconvert_calls, 1, "第 1 次单按触发 reconvert")
    eq(env._control_session.exhausted, true, "全拼不足 5 个应标记 exhausted")
    eq(env._control_session.tap_count, 2, "tap_count 递增为 2")
    eq(_G[ACTIVE_KEY].text, "经理", "第 1 次置顶候选文本")
    eq(_G[ACTIVE_KEY].label, "✦AI·换", "第 1 次标签")

    local _, r2 = tap_control(env)
    eq(r2, kAccepted, "第 2 次单按返回 kAccepted")
    eq(reconvert_calls, 1, "耗尽后第 2 次单按不应再请求 reconvert")
    eq(_G[ACTIVE_KEY].text, "经理", "第 2 次保留原候选文本")
    eq(_G[ACTIVE_KEY].label, "✦AI·无更多", "第 2 次改标 ✦AI·无更多")

    local _, r3 = tap_control(env)
    eq(r3, kAccepted, "第 3 次单按返回 kAccepted")
    eq(reconvert_calls, 1, "耗尽后第 3 次单按仍不应请求 reconvert")
    eq(_G[ACTIVE_KEY].label, "✦AI·无更多", "第 3 次保持 ✦AI·无更多")
end)

test("边界回归：开关关闭时 Control_R 触发换候选与耗尽短路正常", function()
    local ctx = make_context({
        input = "jingli",
        text = "经历",
        preedit = "jingli",
    })
    local env = make_env(base_cfg(false))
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

    local _, r1 = tap_control(env, true)
    eq(r1, kAccepted, "Control_R 第 1 次单按返回 kAccepted")
    eq(omlx_calls, 0, "Control_R 本地模型请求次数为 0")
    eq(reconvert_calls, 1, "Control_R 第 1 次触发 reconvert")
    eq(_G[ACTIVE_KEY].text, "经理", "Control_R 置顶候选文本")
    eq(_G[ACTIVE_KEY].label, "✦AI·换", "Control_R 置顶标签")

    local _, r2 = tap_control(env, true)
    eq(r2, kAccepted, "Control_R 第 2 次单按返回 kAccepted")
    eq(reconvert_calls, 1, "Control_R 第 2 次应耗尽短路无额外请求")
    eq(_G[ACTIVE_KEY].label, "✦AI·无更多", "Control_R 第 2 次改标 ✦AI·无更多")
end)

test("边界回归：含 contact_name 隐私候选时 rejected_list 隔离且本地去重保留", function()
    local menu_cands = {
        { text = "经历", start = 0, _end = 6, preedit = "jingli", type = "predicted" },
        { text = "张三", start = 0, _end = 6, preedit = "jingli", type = "contact_name" },
        { text = "建立", start = 0, _end = 6, preedit = "jingli", type = "phrase" },
    }
    local ctx = make_context({
        input = "jingli",
        text = "经历",
        preedit = "jingli",
        menu_candidates = menu_cands,
    })
    local env = make_env(base_cfg(false))
    env.engine = { context = ctx }

    local seen_rejected_list = nil
    local seen_rejected_set = nil
    env._request_fn = function() return nil end
    env._reconvert_batch_request_fn = function(cfg, seg_input, ctx_text, pinyin_clue, rejected_list, rejected_set)
        seen_rejected_list = rejected_list
        seen_rejected_set = rejected_set
        -- 模拟模型返回了隐私候选「张三」和普通候选「经理」，验证本地精确去重过滤
        return { "张三", "经理" }
    end

    local _, up_ret = tap_control(env)
    eq(up_ret, kAccepted, "单按返回 kAccepted")
    truthy(list_contains(seen_rejected_list, "经历"), "rejected_list 应包含普通首选「经历」")
    truthy(list_contains(seen_rejected_list, "建立"), "rejected_list 应包含普通候选「建立」")
    eq(list_contains(seen_rejected_list, "张三"), false, "rejected_list 不得包含 contact_name 隐私候选「张三」")
    eq(seen_rejected_set["张三"], true, "rejected_set 应保留隐私候选「张三」用于本地去重")
    eq(_G[ACTIVE_KEY].text, "经理", "本地去重应过滤掉「张三」")
    eq(#_G[ACTIVE_KEY].candidates, 1, "过滤后应仅剩 1 个活跃候选")
end)

test("边界回归：开关关闭时 Control+Return / Option+Return 润色与缓存无回归", function()
    local input = "mingtianzaoshangkaihui"
    local source = "明天早上开会"
    local polish_resp = table.concat({
        "明天早上开会",
        "明早开会",
        "明日上午召开会议",
        "明天上午方便开会吗",
        "Let's have a meeting tomorrow morning.",
    }, "<<<ALT>>>")

    -- 1. Control+Return 主触发 + 随后松开 Control_L 不得误触单按 reconvert
    local ctx = make_context({ input = input, text = source, preedit = input })
    local cfg = base_cfg(false)
    cfg.polish_enabled = true
    local env = make_env(cfg)
    env.engine = { context = ctx }

    local omlx_calls = 0
    local reconvert_calls = 0
    local polish_calls = 0
    env._request_fn = function() omlx_calls = omlx_calls + 1; return nil end
    env._reconvert_batch_request_fn = function() reconvert_calls = reconvert_calls + 1; return { "明早开会" } end
    env._polish_request_fn = function() polish_calls = polish_calls + 1; return polish_resp end

    ai_fix.func(make_control_key(false), env)
    local ctrl_ret = ai_fix.func(make_return_key("ctrl"), env)
    local ctrl_up_ret = ai_fix.func(make_control_key(true), env)
    eq(ctrl_ret, kAccepted, "Control+Return 返回 kAccepted")
    eq(ctrl_up_ret, kNoop, "组合键后松开 Control_L 返回 kNoop（防误触）")
    eq(polish_calls, 1, "Control+Return 触发润色 1 次")
    eq(omlx_calls, 0, "润色不触发本地模型")
    eq(reconvert_calls, 0, "润色及松开 Control 不触发 reconvert")
    truthy(_G[ACTIVE_KEY], "应设置润色候选")
    eq(_G[ACTIVE_KEY].kind, "polish", "候选类型为 polish")
    eq(#_G[ACTIVE_KEY].candidates, 5, "应生成 5 风格润色候选")

    -- 2. 同 env 再次按 Alt+Return（Option+Return）命中润色缓存
    ai_fix._clear_active_entry()
    local alt_cached_ret = ai_fix.func(make_return_key("alt"), env)
    eq(alt_cached_ret, kAccepted, "Alt+Return 命中缓存返回 kAccepted")
    eq(polish_calls, 1, "Alt+Return 应命中缓存无额外请求")
    eq(omlx_calls, 0, "Alt+Return 不触发本地模型")
    eq(reconvert_calls, 0, "Alt+Return 不触发 reconvert")
    eq(_G[ACTIVE_KEY].kind, "polish", "缓存恢复润色候选类型")
    eq(#_G[ACTIVE_KEY].candidates, 5, "缓存恢复 5 风格候选")

    -- 3. 全新 env 直接触发 Alt+Return（Option+Return）
    ai_fix._clear_active_entry()
    local env2 = make_env(cfg)
    env2.engine = { context = ctx }
    local omlx_calls2, reconvert_calls2, polish_calls2 = 0, 0, 0
    env2._request_fn = function() omlx_calls2 = omlx_calls2 + 1; return nil end
    env2._reconvert_batch_request_fn = function() reconvert_calls2 = reconvert_calls2 + 1; return {} end
    env2._polish_request_fn = function() polish_calls2 = polish_calls2 + 1; return polish_resp end

    local alt_ret = ai_fix.func(make_return_key("alt"), env2)
    eq(alt_ret, kAccepted, "独立 Alt+Return 返回 kAccepted")
    eq(polish_calls2, 1, "独立 Alt+Return 触发润色 1 次")
    eq(omlx_calls2, 0, "独立 Alt+Return 不触发本地模型")
    eq(reconvert_calls2, 0, "独立 Alt+Return 不触发 reconvert")
    eq(_G[ACTIVE_KEY].kind, "polish", "独立 Alt+Return 候选类型为 polish")
    eq(#_G[ACTIVE_KEY].candidates, 5, "独立 Alt+Return 生成 5 风格候选")
end)

-- ---------- 配置解析测试 ----------

test("配置默认值：first_fix_enabled 默认开启（true）", function()
    local cfg = ai_fix._load_runtime_config({
        _omlx_settings_path = "/nonexistent/omlx-settings.json",
        _user_data_dir = make_tmpdir(),
    }, true)
    eq(cfg.first_fix_enabled, true, "first_fix_enabled 默认值")
    eq(ai_fix._DEFAULT_FIRST_FIX_ENABLED, true, "DEFAULT_FIRST_FIX_ENABLED 常量")
end)

test("Schema 配置层：ai_fix/first_fix_enabled=false 正确解析为关闭", function()
    local cfg = ai_fix._load_runtime_config({
        _omlx_settings_path = "/nonexistent/omlx-settings.json",
        _user_data_dir = make_tmpdir(),
        engine = { schema = { config = make_schema_config(false) } },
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

test("环境变量层：RIME_AI_FIX_FIRST_FIX_ENABLED 解析 true/false/0/1/非法值", function()
    local dir = make_tmpdir()
    local function load_with(env_val, schema_val)
        local result = nil
        with_env({ RIME_AI_FIX_FIRST_FIX_ENABLED = env_val }, function()
            local env = {
                _omlx_settings_path = "/nonexistent/omlx-settings.json",
                _user_data_dir = dir,
            }
            if schema_val ~= nil then
                env.engine = { schema = { config = make_schema_config(schema_val) } }
            end
            result = ai_fix._load_runtime_config(env, true).first_fix_enabled
        end)
        return result
    end

    eq(load_with("true", false), true, "env=true 覆盖 schema=false")
    eq(load_with("false", true), false, "env=false 覆盖 schema=true")
    eq(load_with("1", false), true, "env=1 覆盖 schema=false")
    eq(load_with("0", true), false, "env=0 覆盖 schema=true")

    for _, bad in ipairs({ "invalid", "maybe", "" }) do
        eq(load_with(bad, false), false, "非法 env=" .. bad .. " 应保留 schema=false")
        eq(load_with(bad, nil), true, "非法 env=" .. bad .. " 无 schema 时应保留默认 true")
    end
end)

test("配置优先级：ai_fix_private.json > env > schema 完整三级优先级", function()
    local dir_empty = make_tmpdir()
    local dir_priv_false = make_tmpdir()
    local dir_priv_true = make_tmpdir()
    local dir_priv_str = make_tmpdir()
    write_file(dir_priv_false .. "/ai_fix_private.json", '{"first_fix_enabled": false}')
    write_file(dir_priv_true .. "/ai_fix_private.json", '{"first_fix_enabled": true}')
    write_file(dir_priv_str .. "/ai_fix_private.json", '{"first_fix_enabled": "true"}')

    local function load_tier(schema_val, env_val, priv_dir)
        local result = nil
        with_env({ RIME_AI_FIX_FIRST_FIX_ENABLED = env_val }, function()
            result = ai_fix._load_runtime_config({
                _omlx_settings_path = "/nonexistent/omlx-settings.json",
                _user_data_dir = priv_dir,
                engine = { schema = { config = make_schema_config(schema_val) } },
            }, true).first_fix_enabled
        end)
        return result
    end

    eq(load_tier(true, "false", dir_empty), false, "env=false 覆盖 schema=true")
    eq(load_tier(false, "true", dir_priv_false), false, "private=false 覆盖 env=true 和 schema=false")
    eq(load_tier(true, "false", dir_priv_true), true, "private=true 覆盖 env=false 和 schema=true")
    eq(load_tier(true, "false", dir_priv_str), false, "private 非布尔字符串应被忽略并回退到 env=false")
end)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then
    for _, f in ipairs(failures) do
        print("  FAIL: " .. f.name .. " -- " .. f.err)
    end
    os.exit(1)
end
