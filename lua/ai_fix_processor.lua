-- 方案 2A：按需本地 AI 整句纠偏处理器（omlx + NexIME v2）
-- 触发键：默认 Alt+Return（仅在 abc 中文组词态触发，避开 ; en_lookup 与 dh 查电话模式）
-- 仅请求本机回环地址（127.0.0.1 / localhost / [::1]），不落盘输入明文，异常或超时 <=500ms 静默降级。

local M = {}

local kRejected = 0
local kAccepted = 1
local kNoop = 2

local DEFAULT_ENDPOINT = "http://127.0.0.1:18088/v1/completions"
local DEFAULT_MODEL = "nexime-qwen3-0.6b-pinyin-v2-mlx"
local DEFAULT_TRIGGER_KEY = "Alt+Return"
local DEFAULT_CONNECT_TIMEOUT = 0.15
local DEFAULT_MAX_TIME = 0.5
local DEFAULT_MAX_TOKENS = 32
local PROCESS_OVERHEAD_SEC = 0.05
local MAX_CTX_CHARS = 32
local CONFIG_REFRESH_SEC = 5

local ACTIVE_KEY = "__rime_ai_fix_active"

-- Standard Mandarin pinyin syllables for greedy fallback segmentation when preedit lacks spaces
local PINYIN_SYLLABLES = {}
do
    local list = {
        "a","ai","an","ang","ao",
        "ba","bai","ban","bang","bao","bei","ben","beng","bi","bian","biao","bie","bin","bing","bo","bu",
        "ca","cai","can","cang","cao","ce","cen","ceng","cha","chai","chan","chang","chao","che","chen","cheng",
        "chi","chong","chou","chu","chua","chuai","chuan","chuang","chui","chun","chuo","ci","cong","cou","cu",
        "cuan","cui","cun","cuo",
        "da","dai","dan","dang","dao","de","dei","den","deng","di","dia","dian","diao","die","ding","diu","dong",
        "dou","du","duan","dui","dun","duo",
        "e","ei","en","eng","er",
        "fa","fan","fang","fei","fen","feng","fiao","fo","fou","fu",
        "ga","gai","gan","gang","gao","ge","gei","gen","geng","gong","gou","gu","gua","guai","guan","guang","gui",
        "gun","guo",
        "ha","hai","han","hang","hao","he","hei","hen","heng","hong","hou","hu","hua","huai","huan","huang","hui",
        "hun","huo",
        "ji","jia","jian","jiang","jiao","jie","jin","jing","jiong","jiu","ju","juan","jue","jun",
        "ka","kai","kan","kang","kao","ke","kei","ken","keng","kong","kou","ku","kua","kuai","kuan","kuang","kui",
        "kun","kuo",
        "la","lai","lan","lang","lao","le","lei","leng","li","lia","lian","liang","liao","lie","lin","ling","liu",
        "lo","long","lou","lu","luan","lue","lun","luo","lv","lve",
        "ma","mai","man","mang","mao","me","mei","men","meng","mi","mian","miao","mie","min","ming","miu","mo",
        "mou","mu",
        "na","nai","nan","nang","nao","ne","nei","nen","neng","ni","nian","niang","niao","nie","nin","ning","niu",
        "nong","nou","nu","nuan","nue","nun","nuo","nv","nve",
        "o","ou",
        "pa","pai","pan","pang","pao","pei","pen","peng","pi","pian","piao","pie","pin","ping","po","pou","pu",
        "qi","qia","qian","qiang","qiao","qie","qin","qing","qiong","qiu","qu","quan","que","qun",
        "ran","rang","rao","re","ren","reng","ri","rong","rou","ru","rua","ruan","rui","run","ruo",
        "sa","sai","san","sang","sao","se","sen","seng","sha","shai","shan","shang","shao","she","shei","shen",
        "sheng","shi","shou","shu","shua","shuai","shuan","shuang","shui","shun","shuo","si","song","sou","su",
        "suan","sui","sun","suo",
        "ta","tai","tan","tang","tao","te","tei","teng","ti","tian","tiao","tie","ting","tong","tou","tu","tuan",
        "tui","tun","tuo",
        "wa","wai","wan","wang","wei","wen","weng","wo","wu",
        "xi","xia","xian","xiang","xiao","xie","xin","xing","xiong","xiu","xu","xuan","xue","xun",
        "ya","yan","yang","yao","ye","yi","yin","ying","yo","yong","you","yu","yuan","yue","yun",
        "za","zai","zan","zang","zao","ze","zei","zen","zeng","zha","zhai","zhan","zhang","zhao","zhe","zhei",
        "zhen","zheng","zhi","zhong","zhou","zhu","zhua","zhuai","zhuan","zhuang","zhui","zhun","zhuo","zi",
        "zong","zou","zu","zuan","zui","zun","zuo",
    }
    for _, s in ipairs(list) do
        PINYIN_SYLLABLES[s] = true
    end
end

local function set_active_entry(input_str, seg_start, seg_end, text, preedit, sig)
    _G[ACTIVE_KEY] = {
        input = input_str,
        seg_start = seg_start,
        seg_end = seg_end,
        text = text,
        preedit = preedit or "",
        sig = sig or "",
    }
end

local function get_active_entry()
    local a = _G[ACTIVE_KEY]
    if type(a) ~= "table" then
        return nil
    end
    return a
end

local function clear_active_entry()
    _G[ACTIVE_KEY] = nil
end

local function sync_active_with_context(ctx)
    local active = get_active_entry()
    if not active then
        return
    end
    if not ctx or not ctx:is_composing() then
        clear_active_entry()
        return
    end
    local input_str = ctx.input or ""
    if input_str ~= active.input then
        clear_active_entry()
        return
    end
    local comp = ctx.composition
    if not comp or comp:empty() then
        clear_active_entry()
        return
    end
    local seg = comp:back()
    if not seg or seg.start ~= active.seg_start or seg._end ~= active.seg_end then
        clear_active_entry()
    end
end

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return s:match("^%s*(.-)%s*$") or ""
end

local function shell_quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function format_host_endpoint(host, port)
    if type(host) ~= "string" or #host == 0 then
        return nil
    end
    local p = tonumber(port)
    if not p or p <= 0 then
        return nil
    end
    local h = host
    if h == "0.0.0.0" or h == "::" then
        h = "127.0.0.1"
    elseif h:find(":", 1, true) and h:sub(1, 1) ~= "[" then
        h = "[" .. h .. "]"
    end
    return string.format("http://%s:%d/v1/completions", h, math.floor(p))
end

local function is_loopback_endpoint(url)
    if type(url) ~= "string" then
        return false
    end
    if url:match("^http://127%.0%.0%.1:%d+/") then
        return true
    end
    if url:match("^http://localhost:%d+/") then
        return true
    end
    if url:match("^http://%[::1%]:%d+/") then
        return true
    end
    return false
end

-- Pure-Lua JSON encoder (sufficient for request payload)
local function json_escape_str(s)
    local out = s:gsub('[\\"\b\f\n\r\t]', {
        ["\\"] = "\\\\",
        ['"'] = '\\"',
        ["\b"] = "\\b",
        ["\f"] = "\\f",
        ["\n"] = "\\n",
        ["\r"] = "\\r",
        ["\t"] = "\\t",
    })
    out = out:gsub("[%z\1-\31]", function(c)
        return string.format("\\u%04x", string.byte(c))
    end)
    return '"' .. out .. '"'
end

local function json_encode(val)
    local t = type(val)
    if val == nil then
        return "null"
    elseif t == "boolean" then
        return val and "true" or "false"
    elseif t == "number" then
        return tostring(val)
    elseif t == "string" then
        return json_escape_str(val)
    elseif t == "table" then
        local is_array = (#val > 0)
        if is_array then
            for k, _ in pairs(val) do
                if type(k) ~= "number" or k < 1 or k > #val or k % 1 ~= 0 then
                    is_array = false
                    break
                end
            end
        end
        local parts = {}
        if is_array then
            for i = 1, #val do
                parts[#parts + 1] = json_encode(val[i])
            end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            for k, v in pairs(val) do
                parts[#parts + 1] = json_escape_str(tostring(k)) .. ":" .. json_encode(v)
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    end
    return "null"
end

-- Pure-Lua JSON decoder (RFC 8259 compliant, handles UTF-16 surrogates)
local function codepoint_to_utf8(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(
            0xC0 + math.floor(cp / 0x40),
            0x80 + (cp % 0x40)
        )
    elseif cp < 0x10000 then
        return string.char(
            0xE0 + math.floor(cp / 0x1000),
            0x80 + (math.floor(cp / 0x40) % 0x40),
            0x80 + (cp % 0x40)
        )
    else
        return string.char(
            0xF0 + math.floor(cp / 0x40000),
            0x80 + (math.floor(cp / 0x1000) % 0x40),
            0x80 + (math.floor(cp / 0x40) % 0x40),
            0x80 + (cp % 0x40)
        )
    end
end

local function json_decode(str)
    if type(str) ~= "string" then
        return nil, "not a string"
    end
    local pos = 1
    local len = #str

    local function skip_ws()
        local _, next_pos = str:find("^[ \t\r\n]*", pos)
        if next_pos then
            pos = next_pos + 1
        end
    end

    local parse_value

    local function parse_string()
        pos = pos + 1
        local parts = {}
        while pos <= len do
            local ch = str:sub(pos, pos)
            if ch == '"' then
                pos = pos + 1
                return table.concat(parts)
            elseif ch == "\\" then
                local esc = str:sub(pos + 1, pos + 1)
                if esc == "" then
                    return nil, "unterminated escape"
                elseif esc == '"' or esc == "\\" or esc == "/" then
                    parts[#parts + 1] = esc
                    pos = pos + 2
                elseif esc == "b" then
                    parts[#parts + 1] = "\b"
                    pos = pos + 2
                elseif esc == "f" then
                    parts[#parts + 1] = "\f"
                    pos = pos + 2
                elseif esc == "n" then
                    parts[#parts + 1] = "\n"
                    pos = pos + 2
                elseif esc == "r" then
                    parts[#parts + 1] = "\r"
                    pos = pos + 2
                elseif esc == "t" then
                    parts[#parts + 1] = "\t"
                    pos = pos + 2
                elseif esc == "u" then
                    local hex = str:sub(pos + 2, pos + 5)
                    local cp = tonumber(hex, 16)
                    if not cp or #hex ~= 4 then
                        return nil, "invalid unicode escape"
                    end
                    pos = pos + 6
                    if cp >= 0xD800 and cp <= 0xDBFF and str:sub(pos, pos + 1) == "\\u" then
                        local hex2 = str:sub(pos + 2, pos + 5)
                        local cp2 = tonumber(hex2, 16)
                        if cp2 and #hex2 == 4 and cp2 >= 0xDC00 and cp2 <= 0xDFFF then
                            cp = 0x10000 + (cp - 0xD800) * 0x400 + (cp2 - 0xDC00)
                            pos = pos + 6
                        end
                    end
                    parts[#parts + 1] = codepoint_to_utf8(cp)
                else
                    return nil, "invalid escape: " .. esc
                end
            else
                local next_special = str:find('[\\"]', pos)
                if not next_special then
                    return nil, "unterminated string"
                end
                parts[#parts + 1] = str:sub(pos, next_special - 1)
                pos = next_special
            end
        end
        return nil, "unterminated string"
    end

    local function parse_number()
        local s, e = str:find("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
        if not s then
            return nil, "invalid number"
        end
        local num = tonumber(str:sub(s, e))
        if not num then
            return nil, "invalid number"
        end
        pos = e + 1
        return num
    end

    local function parse_array()
        pos = pos + 1
        local arr = {}
        skip_ws()
        if str:sub(pos, pos) == "]" then
            pos = pos + 1
            return arr
        end
        while pos <= len do
            local val, err = parse_value()
            if err then
                return nil, err
            end
            arr[#arr + 1] = val
            skip_ws()
            local ch = str:sub(pos, pos)
            if ch == "]" then
                pos = pos + 1
                return arr
            elseif ch == "," then
                pos = pos + 1
            else
                return nil, "expected , or ]"
            end
        end
        return nil, "unterminated array"
    end

    local function parse_object()
        pos = pos + 1
        local obj = {}
        skip_ws()
        if str:sub(pos, pos) == "}" then
            pos = pos + 1
            return obj
        end
        while pos <= len do
            skip_ws()
            if str:sub(pos, pos) ~= '"' then
                return nil, "expected string key"
            end
            local key, kerr = parse_string()
            if kerr then
                return nil, kerr
            end
            skip_ws()
            if str:sub(pos, pos) ~= ":" then
                return nil, "expected :"
            end
            pos = pos + 1
            local val, verr = parse_value()
            if verr then
                return nil, verr
            end
            obj[key] = val
            skip_ws()
            local ch = str:sub(pos, pos)
            if ch == "}" then
                pos = pos + 1
                return obj
            elseif ch == "," then
                pos = pos + 1
            else
                return nil, "expected , or }"
            end
        end
        return nil, "unterminated object"
    end

    parse_value = function()
        skip_ws()
        if pos > len then
            return nil, "unexpected end"
        end
        local ch = str:sub(pos, pos)
        if ch == '"' then
            return parse_string()
        elseif ch == "{" then
            return parse_object()
        elseif ch == "[" then
            return parse_array()
        elseif ch == "t" and str:sub(pos, pos + 3) == "true" then
            pos = pos + 4
            return true
        elseif ch == "f" and str:sub(pos, pos + 4) == "false" then
            pos = pos + 5
            return false
        elseif ch == "n" and str:sub(pos, pos + 3) == "null" then
            pos = pos + 4
            return nil
        elseif ch == "-" or (ch >= "0" and ch <= "9") then
            return parse_number()
        end
        return nil, "unexpected character: " .. ch
    end

    local result, err = parse_value()
    if err then
        return nil, err
    end
    return result, nil
end

local function read_json_file(path)
    if not path or path == "" then
        return nil
    end
    local f = io.open(path, "r")
    if not f then
        return nil
    end
    local content = f:read("*a")
    f:close()
    if not content or #content == 0 then
        return nil
    end
    local ok, decoded = pcall(json_decode, content)
    if ok and type(decoded) == "table" then
        return decoded
    end
    return nil
end

-- Precedence (lowest to highest):
--   hardcoded defaults < ~/.omlx/settings.json < rime_ice.custom.yaml (schema.config)
--   < environment variables (RIME_AI_FIX_*) < <user_data_dir>/ai_fix_private.json (0600)
local function load_runtime_config(env, force)
    local now = os.time()
    if not force and env._ai_cfg and (now - (env._ai_cfg_ts or 0)) < CONFIG_REFRESH_SEC then
        return env._ai_cfg
    end

    local cfg = {
        enabled = true,
        endpoint = DEFAULT_ENDPOINT,
        model = DEFAULT_MODEL,
        api_key = "",
        trigger_key = DEFAULT_TRIGGER_KEY,
        connect_timeout = DEFAULT_CONNECT_TIMEOUT,
        max_time = DEFAULT_MAX_TIME,
        max_tokens = DEFAULT_MAX_TOKENS,
    }

    -- 1. Local omlx settings fallback (lowest override, also supplies auth.api_key)
    local omlx_path = env and env._omlx_settings_path
    if not omlx_path then
        local home = os.getenv("HOME")
        if home and #home > 0 then
            omlx_path = home .. "/.omlx/settings.json"
        end
    end
    if omlx_path and #omlx_path > 0 then
        local omlx_cfg = read_json_file(omlx_path)
        if omlx_cfg then
            if type(omlx_cfg.server) == "table" then
                local ep = format_host_endpoint(omlx_cfg.server.host, omlx_cfg.server.port)
                if ep then
                    cfg.endpoint = ep
                end
            end
            if type(omlx_cfg.auth) == "table" and type(omlx_cfg.auth.api_key) == "string" then
                cfg.api_key = omlx_cfg.auth.api_key
            end
        end
    end

    -- 2. Schema config (rime_ice.custom.yaml ai_fix/*; non-secret overrides)
    if env and env.engine and env.engine.schema and env.engine.schema.config then
        local sc = env.engine.schema.config
        local ep = sc:get_string("ai_fix/endpoint")
        if ep and #ep > 0 then cfg.endpoint = ep end
        local md = sc:get_string("ai_fix/model")
        if md and #md > 0 then cfg.model = md end
        local tk = sc:get_string("ai_fix/trigger_key")
        if tk and #tk > 0 then cfg.trigger_key = tk end
        local ct = sc:get_double("ai_fix/connect_timeout")
        if ct and ct > 0 then cfg.connect_timeout = ct end
        local mt = sc:get_double("ai_fix/max_time")
        if mt and mt > 0 then cfg.max_time = mt end
        local mtok = sc:get_int("ai_fix/max_tokens")
        if mtok and mtok > 0 then cfg.max_tokens = mtok end
    end

    -- 3. Environment variable overrides
    local env_ep = os.getenv("RIME_AI_FIX_ENDPOINT")
    if env_ep and #env_ep > 0 then cfg.endpoint = env_ep end
    local env_md = os.getenv("RIME_AI_FIX_MODEL")
    if env_md and #env_md > 0 then cfg.model = env_md end
    local env_key = os.getenv("RIME_AI_FIX_API_KEY")
    if env_key and #env_key > 0 then cfg.api_key = env_key end

    -- 4. Local private override file (<user_data_dir>/ai_fix_private.json, 0600)
    local user_dir = (env and env._user_data_dir)
        or (rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir())
        or ""
    if #user_dir > 0 then
        local priv = read_json_file(user_dir .. "/ai_fix_private.json")
        if priv then
            if priv.enabled == false then cfg.enabled = false end
            if type(priv.endpoint) == "string" and #priv.endpoint > 0 then cfg.endpoint = priv.endpoint end
            if type(priv.model) == "string" and #priv.model > 0 then cfg.model = priv.model end
            if type(priv.api_key) == "string" and #priv.api_key > 0 then cfg.api_key = priv.api_key end
            if type(priv.trigger_key) == "string" and #priv.trigger_key > 0 then cfg.trigger_key = priv.trigger_key end
            if tonumber(priv.connect_timeout) and tonumber(priv.connect_timeout) > 0 then
                cfg.connect_timeout = tonumber(priv.connect_timeout)
            end
            if tonumber(priv.max_time) and tonumber(priv.max_time) > 0 then
                cfg.max_time = tonumber(priv.max_time)
            end
            if tonumber(priv.max_tokens) and tonumber(priv.max_tokens) > 0 then
                cfg.max_tokens = math.floor(tonumber(priv.max_tokens))
            end
        end
    end

    env._ai_cfg = cfg
    env._ai_cfg_ts = now
    return cfg
end

local function utf8_tail(text, max_chars)
    if type(text) ~= "string" or #text == 0 then
        return ""
    end
    local starts = {}
    local i = 1
    local n = #text
    while i <= n do
        starts[#starts + 1] = i
        local b = text:byte(i)
        if b < 0x80 then
            i = i + 1
        elseif b >= 0xC2 and b <= 0xDF then
            i = i + 2
        elseif b >= 0xE0 and b <= 0xEF then
            i = i + 3
        elseif b >= 0xF0 and b <= 0xF4 then
            i = i + 4
        else
            i = i + 1
        end
    end
    if #starts <= max_chars then
        return text
    end
    local start_idx = starts[#starts - max_chars + 1]
    return text:sub(start_idx)
end

local function extract_context_text(context, comp, seg)
    local parts = {}
    local ok, history = pcall(function() return context.commit_history end)
    if ok and history and history.empty and not history:empty() and history.to_table then
        local ok_tbl, raw = pcall(function() return history:to_table() end)
        if ok_tbl and type(raw) == "table" then
            local start_i = math.max(1, #raw - 1)
            for i = start_i, #raw do
                local t = raw[i] and raw[i].text
                if type(t) == "string" and #t > 0 then
                    parts[#parts + 1] = t
                end
            end
        end
    end

    -- Include any confirmed segments preceding the active segment
    if comp and comp.toSegmentation then
        pcall(function()
            local segs = comp:toSegmentation()
            if segs and segs.get_at then
                local n = type(segs.size) == "function" and segs:size() or segs.size
                if type(n) == "number" and n >= 2 then
                    for i = 0, n - 2 do
                        local s = segs:get_at(i)
                        if s and s.get_selected_candidate then
                            local c = s:get_selected_candidate()
                            if c and type(c.text) == "string" and #c.text > 0 then
                                parts[#parts + 1] = c.text
                            end
                        end
                    end
                end
            end
        end)
    end

    local combined = table.concat(parts)
    combined = combined:gsub("[\r\n\t]", "")
    return utf8_tail(combined, MAX_CTX_CHARS)
end

local function segment_continuous_pinyin(raw)
    local s = raw:lower():gsub("[^a-z]", "")
    local tokens = {}
    local i = 1
    local n = #s
    while i <= n do
        local matched = nil
        local max_len = math.min(6, n - i + 1)
        for l = max_len, 2, -1 do
            local sub = s:sub(i, i + l - 1)
            if PINYIN_SYLLABLES[sub] then
                matched = sub
                break
            end
        end
        if not matched then
            matched = s:sub(i, i)
        end
        tokens[#tokens + 1] = "<py:" .. matched .. ">"
        i = i + #matched
    end
    return tokens
end

local function build_syllable_tokens(preedit, fallback_input)
    local src = ""
    if type(preedit) == "string" and #preedit > 0 then
        local ascii_tail = preedit:match("([A-Za-z][A-Za-z%s']*)$")
        src = ascii_tail or preedit
    end
    if #trim(src) == 0 then
        src = fallback_input or ""
    end

    local trimmed = trim(src)
    local has_delimiters = trimmed:find("[%s']") ~= nil
    local tokens = {}

    if has_delimiters then
        for word in trimmed:gmatch("[A-Za-z]+") do
            local syl = word:lower()
            if #syl <= 6 or PINYIN_SYLLABLES[syl] then
                tokens[#tokens + 1] = "<py:" .. syl .. ">"
            else
                for _, part in ipairs(segment_continuous_pinyin(syl)) do
                    tokens[#tokens + 1] = part
                end
            end
        end
    else
        local letters = trimmed:lower():gsub("[^a-z]", "")
        if #letters > 0 then
            if #letters <= 6 and PINYIN_SYLLABLES[letters] then
                tokens[1] = "<py:" .. letters .. ">"
            else
                tokens = segment_continuous_pinyin(letters)
            end
        end
    end

    if #tokens == 0 and type(fallback_input) == "string" then
        tokens = segment_continuous_pinyin(fallback_input)
    end
    return table.concat(tokens)
end

local function resolve_preedit_for_request(context, seg, cand, input_str)
    if cand and cand.type ~= "ai_fix" and type(cand.preedit) == "string" and #trim(cand.preedit) > 0 then
        return cand.preedit
    end

    if cand and type(cand.preedit) == "string" and cand.preedit:find("[%s']") and #trim(cand.preedit) > 0 then
        return cand.preedit
    end

    local active = get_active_entry()
    if active
        and active.input == input_str
        and active.seg_start == seg.start
        and active.seg_end == seg._end
        and type(active.preedit) == "string"
        and #trim(active.preedit) > 0
    then
        return active.preedit
    end

    local menu_preedit = nil
    if seg and seg.menu then
        pcall(function()
            local cnt = seg.menu.candidate_count and seg.menu:candidate_count() or 0
            local limit = math.min(cnt, 5)
            for i = 0, limit - 1 do
                local mc = seg.menu.get_candidate_at and seg.menu:get_candidate_at(i)
                if mc and mc.type ~= "ai_fix" and type(mc.preedit) == "string" and #trim(mc.preedit) > 0 then
                    menu_preedit = mc.preedit
                    break
                end
            end
        end)
    end
    return menu_preedit or ""
end

local function sanitize_completion(text)
    if type(text) ~= "string" then
        return nil
    end
    local s = text
    s = s:gsub("<[Tt][Hh][Ii][Nn][Kk]>.-</[Tt][Hh][Ii][Nn][Kk]>", "")
    s = s:gsub("<[Tt][Hh][Ii][Nn][Kk]>.*$", "")
    s = s:gsub("</[Tt][Hh][Ii][Nn][Kk]>", "")
    s = s:gsub("<|[^|]*|>", "")
    s = s:gsub("<[Pp][Yy]:[^>]*>", "")
    s = s:gsub("[\r\n]+", "")
    s = trim(s)
    if #s == 0 then
        return nil
    end
    return s
end

local function create_secret_curl_cfg(api_key)
    local p = io.popen('umask 077 && /usr/bin/mktemp "${TMPDIR:-/tmp}/rime_aifix.XXXXXXXXXX" 2>/dev/null', "r")
    if not p then
        return nil
    end
    local path = trim(p:read("*a") or "")
    p:close()
    if #path == 0 then
        return nil
    end

    local f = io.open(path, "w")
    if not f then
        os.remove(path)
        return nil
    end
    local clean_key = tostring(api_key):gsub("[\r\n]", "")
    clean_key = clean_key:gsub("\\", "\\\\"):gsub('"', '\\"')
    f:write('header = "Authorization: Bearer ' .. clean_key .. '"\n')
    f:close()
    return path
end

local function request_omlx(cfg, prompt)
    if not is_loopback_endpoint(cfg.endpoint) then
        return nil, "non-loopback endpoint rejected"
    end

    local payload = json_encode({
        model = cfg.model,
        prompt = prompt,
        max_tokens = cfg.max_tokens,
        temperature = 0,
        stop = { "<|endoftext|>", "\n" },
        stream = false,
    })

    local auth_file = nil
    if cfg.api_key and #cfg.api_key > 0 then
        auth_file = create_secret_curl_cfg(cfg.api_key)
        if not auth_file then
            return nil, "failed to prepare auth header"
        end
    end

    local curl_max_time = math.max(0.05, (cfg.max_time or DEFAULT_MAX_TIME) - PROCESS_OVERHEAD_SEC)
    local curl_connect_timeout = math.min(cfg.connect_timeout or DEFAULT_CONNECT_TIMEOUT, curl_max_time)

    local ok_call, raw_out = pcall(function()
        local parts = {
            "/usr/bin/curl",
            "-sS",
            "--noproxy", shell_quote("*"),
            "--connect-timeout", string.format("%.3f", curl_connect_timeout),
            "--max-time", string.format("%.3f", curl_max_time),
            "-X", "POST",
            "-H", shell_quote("Content-Type: application/json"),
            "-w", shell_quote("\n%{http_code}"),
        }
        if auth_file then
            parts[#parts + 1] = "-K"
            parts[#parts + 1] = shell_quote(auth_file)
        end
        parts[#parts + 1] = "--data-raw"
        parts[#parts + 1] = shell_quote(payload)
        parts[#parts + 1] = shell_quote(cfg.endpoint)

        local cmd = table.concat(parts, " ") .. " 2>/dev/null"
        local pipe = io.popen(cmd, "r")
        if not pipe then
            return nil
        end
        local data = pipe:read("*a")
        pipe:close()
        return data
    end)

    if auth_file then
        os.remove(auth_file)
    end

    if not ok_call or type(raw_out) ~= "string" or #raw_out == 0 then
        return nil, "curl failed"
    end

    local body, status_str = raw_out:match("^(.*)\n(%d%d%d)%s*$")
    if not body or tonumber(status_str) ~= 200 then
        return nil, "http status " .. tostring(status_str)
    end

    local parsed, perr = json_decode(body)
    if not parsed or type(parsed.choices) ~= "table" or type(parsed.choices[1]) ~= "table" then
        return nil, perr or "invalid response json"
    end

    local text = sanitize_completion(parsed.choices[1].text)
    if not text then
        return nil, "empty completion"
    end
    return text, nil
end

local function is_trigger_key(key, trigger_key)
    local repr = key:repr()
    if repr == trigger_key then
        return true
    end
    if trigger_key == DEFAULT_TRIGGER_KEY then
        if repr == "Alt+KP_Enter" then
            return true
        end
        if key:alt() and not key:ctrl() and not key:super() and not key:shift() then
            local kc = key.keycode
            if kc == 0xff0d or kc == 0xff8d then
                return true
            end
        end
    end
    return false
end

function M.init(env)
    load_runtime_config(env, true)
    local context = env and env.engine and env.engine.context
    if context then
        if context.commit_notifier and context.commit_notifier.connect then
            pcall(function()
                env.commit_notifier = context.commit_notifier:connect(function()
                    clear_active_entry()
                end)
            end)
        end
        if context.update_notifier and context.update_notifier.connect then
            pcall(function()
                env.update_notifier = context.update_notifier:connect(function(ctx)
                    sync_active_with_context(ctx)
                end)
            end)
        end
    end
end

function M.fini(env)
    clear_active_entry()
    if env then
        if env.commit_notifier then
            pcall(function() env.commit_notifier:disconnect() end)
            env.commit_notifier = nil
        end
        if env.update_notifier then
            pcall(function() env.update_notifier:disconnect() end)
            env.update_notifier = nil
        end
    end
end

function M.func(key, env)
    if key:release() then
        return kNoop
    end

    local cfg = load_runtime_config(env, false)
    if not cfg.enabled then
        return kNoop
    end

    if not is_trigger_key(key, cfg.trigger_key) then
        return kNoop
    end

    local context = env.engine and env.engine.context
    if not context or not context:is_composing() then
        clear_active_entry()
        return kNoop
    end

    if context:get_option("ascii_mode") then
        return kNoop
    end

    local input_str = context.input or ""
    if #input_str == 0 or input_str:sub(1, 1) == ";" then
        return kNoop
    end

    local comp = context.composition
    if not comp or comp:empty() then
        clear_active_entry()
        return kNoop
    end

    local seg = comp:back()
    if not seg then
        return kNoop
    end

    if not seg:has_tag("abc")
        or seg:has_tag("en_lookup")
        or seg:has_tag("punct")
        or seg:has_tag("radical_lookup")
        or seg:has_tag("raw")
    then
        return kNoop
    end

    local seg_input = input_str:sub(seg.start + 1, seg._end)
    local seg_lower = seg_input:lower()
    local input_lower = input_str:lower()
    if (#seg_lower >= 3 and seg_lower:sub(1, 2) == "dh")
        or (#input_lower >= 3 and input_lower:sub(1, 2) == "dh")
    then
        return kNoop
    end

    local cand = context:get_selected_candidate()
    if not cand and seg.get_selected_candidate then
        cand = seg:get_selected_candidate()
    end
    if cand and (cand.type == "contact_phone" or cand.type == "contact_name" or cand.type == "en_raw") then
        return kNoop
    end

    local raw_preedit = resolve_preedit_for_request(context, seg, cand, input_str)
    local py_tokens = build_syllable_tokens(raw_preedit, seg_input)
    if #py_tokens == 0 then
        return kAccepted
    end

    local ctx_text = extract_context_text(context, comp, seg)
    local prompt = "<|ctx|>" .. ctx_text .. "<|scheme:quanpin|><|py|>" .. py_tokens .. "<|out|>"

    local requester = env._request_fn or request_omlx
    local ai_text = requester(cfg, prompt)
    if ai_text and #ai_text > 0 then
        set_active_entry(input_str, seg.start, seg._end, ai_text, raw_preedit, prompt)
    else
        clear_active_entry()
    end

    if context.refresh_non_confirmed_composition then
        context:refresh_non_confirmed_composition()
    end
    return kAccepted
end

-- Expose internal helpers for isolated unit testing without altering Rime runtime contract
M._json_encode = json_encode
M._json_decode = json_decode
M._build_syllable_tokens = build_syllable_tokens
M._sanitize_completion = sanitize_completion
M._is_loopback_endpoint = is_loopback_endpoint
M._format_host_endpoint = format_host_endpoint
M._load_runtime_config = load_runtime_config
M._request_omlx = request_omlx
M._clear_active_entry = clear_active_entry

return M
