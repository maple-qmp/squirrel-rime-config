# Squirrel Rime 个人定制配置（Private）

本仓库用于备份与同步 macOS 鼠须管（Squirrel）输入法的**非隐私定制资产**（补丁配置、自定义 Lua 插件与维护脚本）。

底层词库与基础方案由上游 [iDvel/rime-ice](https://github.com/iDvel/rime-ice) 直接在 `~/Library/Rime` 跟踪维护，本仓库与上游彻底解耦，确保 `~/Library/Rime` 随时可执行 `git pull --ff-only`。

## 目录结构与文件映射

| 仓库路径 | 本地 `~/Library/Rime` 路径 | 说明 |
|---|---|---|
| `default.custom.yaml` | `default.custom.yaml` | 全局补丁：仅启用 `rime_ice`、每页 5 候选、禁用左右 Shift 切英文、`,` / `.` 翻页 |
| `rime_ice.custom.yaml` | `rime_ice.custom.yaml` | 方案补丁：取消纯英文模式切换、挂载万象语言模型、`;` 英文前缀及自定义 Lua 挂载 |
| `rime_ice_local.dict.yaml` | `rime_ice_local.dict.yaml` | 本地入口词典：前置挂载 `custom_fix`，再显式导入 `cn_dicts/*` 与上游 `rime_ice` |
| `custom_fix.dict.yaml` | `custom_fix.dict.yaml` | 非隐私高频易混词纠偏词典：补齐并校准「又/有、在/再、的/地/得、做/作」词条与权重 |
| `squirrel.custom.yaml` | `squirrel.custom.yaml` | 前端补丁：原生 macOS 列式（竖排）毛玻璃外观及终端/浏览器/Telegram 排版兼容 |
| `lua/smart_punct.lua` | `lua/smart_punct.lua` | 前文语境智能 `.`/`。` 与 `/`/`、`，支持 AI 斜杠命令实时直通 |
| `lua/en_prefix_fallback.lua` | `lua/en_prefix_fallback.lua` | `;` 英文前缀词库外生词兜底、自动记忆至 `en_user_private.txt` 与 `;`/`abc` 双模式实时前缀补全 |
| `lua/en_prefix_autocap.lua` | `lua/en_prefix_autocap.lua` | `;` 英文前缀自动大小写补齐与 `abc` 混输模式生词补全排序协调 |
| `lua/semicolon_hint_filter.lua` | `lua/semicolon_hint_filter.lua` | 为单按 `;` 产出的全角（`；`）/半角（`;`）候选项添加 `全角` / `半角` 提示注释 |
| `lua/en_lookup_return.lua` | `lua/en_lookup_return.lua` | `;` 英文模式下按回车直接上屏当前高亮候选项（不回退为原始 `;xxx` 编码） |
| `lua/ai_fix_processor.lua` | `lua/ai_fix_processor.lua` | 按需本地 AI 渐进式纠偏与 5 风格润色处理器：第 1 次单按 `Control` 默认调用 `omlx` + `NexIME M1` 纠偏（可用 `first_fix_enabled: false` 关闭、改为直调 `reconvert_model` 换候选）；第 2+ 次单按 `Control` 调用 `8080` + `REJECTED_CONVERSIONS_JSON` 一次批量返回 1-5 个候选（最多 5 个、不强凑）；`Control+Return` / `Option+Return` 单轮 `<<<ALT>>>` 生成 5 风格润色 |
| `lua/ai_fix_filter.lua` | `lua/ai_fix_filter.lua` | 按需本地 AI 纠偏/换候选/5 风格润色滤镜：仅在当前组词触发命中时注入置顶候选（`✦AI` / `✦AI·换` / `✦AI·无更多` / `✦纠错`..`✦英文`）、保留 preedit 并去重 |
| `lua/my_phrases_filter.lua` | `lua/my_phrases_filter.lua` | 读取本地 `my_phrases_private.txt` 实现个人快捷短语精确置顶 |
| `lua/contacts_translator.lua` | `lua/contacts_translator.lua` | 读取本地 `contacts_private.tsv` 实现联系人姓名输入与 `dh` 查电话 |
| `scripts/rime-update.sh` | `rime_update_private.sh` | 一键拉取 `rime-ice`、可选更新万象模型（`--gram`）与通讯录（`--contacts`）、编译并重载 |
| `scripts/sync-contacts.swift` | `sync_contacts_private.swift` | 导出 macOS 通讯录姓名与电话至本地 `contacts_private.tsv`（权限 `0600`） |
| `scripts/sync.sh` | — | 白名单幂等同步脚本（`backup` / `restore` / `diff` / `check`） |

> 维护脚本恢复到本地时映射为 `rime_update_private.sh` 与 `sync_contacts_private.swift`，自动命中上游 `rime-ice` 的 `*private*` 忽略规则，并保留本地原有 shell alias 用法。

## 日常备份同步

在本地修改 `~/Library/Rime` 中的定制配置或自定义 Lua 后，执行：

```bash
# 1. 预览差异（可选）
./scripts/sync.sh diff

# 2. 按白名单从 ~/Library/Rime 备份到本仓库（自动运行安全检查）
./scripts/sync.sh backup

# 3. 核对变更并提交推送
git status
git diff
git add -A
git commit -m "chore: 同步最新 Rime 定制配置"
git push
```

## 新机恢复步骤

### 1. 安装鼠须管并拉取上游雾凇拼音

```bash
brew install --cask squirrel
git clone https://github.com/iDvel/rime-ice.git ~/Library/Rime
```

### 2. 克隆本私有仓库并恢复定制资产

```bash
git clone https://github.com/maple-qmp/squirrel-rime-config.git ~/Code/squirrel-rime-config
cd ~/Code/squirrel-rime-config

# 先预览（可选）
./scripts/sync.sh restore --dry-run

# 执行白名单恢复 + 自动登记 ~/Library/Rime/.git/info/exclude + 编译重载
./scripts/sync.sh restore --deploy
```

### 3. 下载万象中文语言模型

```bash
~/Library/Rime/rime_update_private.sh --gram
```

### 4. 配置常用 Shell Alias（可选，写入 `~/.zshrc`）

```bash
alias rime-update="$HOME/Library/Rime/rime_update_private.sh"
alias rime-sync-contacts="$HOME/Library/Rime/sync_contacts_private.swift"
```

### 5. 本地重建隐私数据（不入库）

- **通讯录姓名与电话**：执行 `rime-sync-contacts`（首次需在「系统设置 → 隐私与安全性 → 通讯录」授权终端），自动生成 `~/Library/Rime/contacts_private.tsv`（权限 `0600`）。
- **个人快捷短语**：按需在本地创建 `~/Library/Rime/my_phrases_private.txt`（每行 `短语<Tab>编码<Tab>权重`），并设置 `chmod 600 ~/Library/Rime/my_phrases_private.txt`，随后执行 `rime-update` 或重新部署。
- **个人英文生词本**：首次通过 `;生词` 上屏词库外英文词时会自动创建 `~/Library/Rime/en_user_private.txt`（权限 `0600`，每行一个生词，支持实时读写）；如需删除误记生词，直接删掉对应行保存即可实时生效，无需重新部署。

### 6. 按需本地 AI 纠偏与 5 风格润色（`omlx` + `NexIME M1` + `8080` 渐进换候选与润色）

- **触发方式**（仅在中文 `abc` 组词态生效；日常打字零触发、零延迟；`;` 英文模式与 `dh` 查电话模式自动跳过；已移除旧「双击 `Control` 润色」冲突路径）：
  1. **第 1 次左 / 右 `Control` 纯单按松开（`Control_L` / `Control_R`）**：默认调用本机回环地址 `127.0.0.1:18088` 的 `omlx`（`nexime-qwen3-0.6b-M1-4scheme-5pct-q8_0-mlx`，严格校验 446 个 `<py:...>` 词表、`lue/nue -> lve/nve` 归一化与错拼/中英混输编码，支持 `scheme` 默认 `quanpin`），将整句纠偏结果置顶为第 1 候选（带 `✦AI` 标记）；当长无空格中英连打（`>= 18` 字母）导致 Rime 仅部分覆盖并残留未解析尾部（`>= 4` 字母）时，自动升级由 `8080`（`reconvert`）直接完整还原并保留 `omlx` 离线回退。内置防误触状态机：按住期间若有其他键（如 `Control+BackSpace`、`Control+Return`、`Control+Shift+3/4`、宿主 `Ctrl+C/V/A`）或按住超过 `500 ms` 长按阈值，立即作废且绝不干扰原组合键。此「首次单按调用本地模型」可用 `first_fix_enabled: false` 关闭（默认 `true` 保持既有行为）：关闭后第 1 次单按跳过本地模型、直接调用 `reconvert_model`（`✦AI·换`）换候选（若同时设置 `reconvert_enabled: false`，则换候选整体禁用、不会触发任何模型请求）；中文组词态校验、防误触状态机与候选置顶逻辑均不变，双击 `Control`、`Control+Return` / `Option+Return` 等其他触发方式也不受影响。
  2. **同一未上屏输入段内，第 2、3… 次再次单按松开 `Control`**：自动升级调用 `127.0.0.1:8080/v1/chat/completions` 一次批量返回 1-5 个转换结果（`✦AI·换`，最多 5 个、不强凑：只有一种合理读法就只出 1 个，多个候选以 `<<<ALT>>>` 分隔、逐个校验去重后整批置顶；返回满 5 个时再按一次才排除已展示整批、请求下一批，返回不足 5 个即视为枚举完毕、标记耗尽，后续单按不再请求、只把整批首个改标 `✦AI·无更多`；首字母简拼例外——候选空间大、不足 5 个只是未枚举完，允许继续单按请求下一批，直到模型明确返回无更多）。排除列表覆盖所有已出现过的词：候选窗第一页已展示的普通候选、NexIME 首选与此前每一批 AI 候选全部记入黑名单（通讯录/个人短语等隐私候选只做本地精确去重、不发给模型），AI 只补用户还没看到的读法；输入为首字母简拼（如 `jl`、`bjdx`）或全拼加尾首字母（如 `jingl`）时按首字母逐字对应枚举，完整拼音仍优先严格同音。采用单轮 `REJECTED_CONVERSIONS_JSON` 黑名单与 `<unimetype_context>` / `<unimetype_target>` XML 隔离（局部残缺首候仅作本地去重而不污染模型上下文），固定 System Prompt 前缀命中上游 Prompt Cache 并支持 `<think>` 短推理剥离（原生思考开关 `reconvert_reasoning_effort` / `polish_reasoning_effort` 默认空 = 关、走 prompt 短 `<think>` 核对；设 `low`/`medium`/`high` 则下发 `reasoning.effort` 开模型原生思考、自动去掉正文 `<think>` 要求并抬高 `max_tokens`/超时下限，设 `none` 显式强制关；可在 `rime_ice.custom.yaml`、环境变量 `RIME_AI_FIX_RECONVERT_REASONING_EFFORT` 或 `ai_fix_private.json` 中设置）、长无空格中英混输边界识别（空格/连字符/缩写大写）与从错转候选独立重解码，以语义通顺、贴合原拼音为硬约束（`reconvert_temperature: 0.1`）；当无其他真正通顺的合理读法时立即返回 `UNIMETYPE_NO_ALTERNATIVE`，保留当前已有候选并在 `comment` 显示轻量徽标 `✦AI·无更多`，且同一未修改输入段后续不再重复打满 `8080`；上屏、`Escape` 或输入串/分段变化时自动清空本段会话黑名单与耗尽状态。
  3. **`Control+Return`（主）与 `Option+Return`（`Alt+Return` / `Alt+KP_Enter`，备用）**：结合前文语境（`<context>`）、完整原始拼音音节线索（`<pinyin>`）与 `<message>` 原文（中英混输未覆盖整段时自动补全整段 `seg_input` 与写回跨度，并对碎片化单字母截断前缀直接回退为完整 `seg_input` 以免乱码干扰）单轮并发出 `<<<ALT>>>` 5 种风格润色，在列式（`stacked`）候选窗一页内竖向展示最多 5 条纯文本候选并在 `comment` 标注徽标：`✦纠错`、`✦精简`、`✦职场`、`✦委婉`、`✦英文`（按 `1`–`5` 直接上屏纯文本，且松开 `Control` 绝不误触单按逻辑）。
- **故障静默降级与鉴权隔离**：仅允许请求本机回环地址（`127.0.0.1` / `localhost` / `[::1]`）。`polish_send_auth` 默认 `auto`，仅在目标端点与 `endpoint` 同源时才继承 `api_key`，避免将 `~/.omlx/settings.json` 的 `omlx` 密钥发往 `8080` 等跨端口服务（也可显式设为 `true` / `false` 或单独设置 `reconvert_api_key` / `polish_api_key`）。当服务未启动、未配置模型、鉴权失败、返回 `UNIMETYPE_NO_ALTERNATIVE`（保留当前候选并标注 `✦AI·无更多` 且短路同段后续请求）、输出因 `finish_reason == "length"` 截断或响应超时时，自动静默保留当前候选，不卡顿或中断输入。
- **启停本地服务**：
  ```bash
  brew services start jundot/omlx/omlx
  brew services stop jundot/omlx/omlx
  ```
- **本地鉴权与配置（不入库）**：配置优先级为 `~/Library/Rime/ai_fix_private.json`（`0600`）> 环境变量 `RIME_AI_FIX_*` > `rime_ice.custom.yaml`（`ai_fix` 非敏感默认配置：纠偏默认 `http://127.0.0.1:18088/v1/completions` / `nexime-qwen3-0.6b-M1-4scheme-5pct-q8_0-mlx`，首次单按本地模型开关默认 `first_fix_enabled: true`（对应环境变量 `RIME_AI_FIX_FIRST_FIX_ENABLED`），换候选默认 `http://127.0.0.1:8080/v1/chat/completions` / `codebuddy/deepseek-v4.1-flash`、`reconvert_max_time: 8`、`reconvert_max_tokens: 512`、`reconvert_temperature: 0.1`，5 风格润色默认 `Control+Return` + `Alt+Return`、`polish_max_time: 10`、`polish_max_tokens: 768`、`polish_temperature: 0.15`、`polish_send_auth: auto`）> `~/.omlx/settings.json`。API Key 仅保存在本机 `~/Library/Rime/ai_fix_private.json`，严禁写入仓库；如需填写密钥或覆盖默认端点/模型，可在本地创建 `~/Library/Rime/ai_fix_private.json` 并执行 `chmod 600 ~/Library/Rime/ai_fix_private.json`：
  ```json
  {
    "endpoint": "http://127.0.0.1:18088/v1/completions",
    "model": "nexime-qwen3-0.6b-M1-4scheme-5pct-q8_0-mlx",
    "scheme": "quanpin",
    "api_key": "<YOUR_OMLX_API_KEY>",
    "first_fix_enabled": true,
    "reconvert_enabled": true,
    "reconvert_endpoint": "http://127.0.0.1:8080/v1/chat/completions",
    "reconvert_model": "codebuddy/deepseek-v4.1-flash",
    "reconvert_max_time": 8,
    "reconvert_max_tokens": 512,
    "reconvert_temperature": 0.1,
    "reconvert_reasoning_effort": "",
    "polish_enabled": true,
    "polish_trigger_key": "Control+Return",
    "polish_fallback_trigger_key": "Alt+Return",
    "polish_endpoint": "http://127.0.0.1:8080/v1/chat/completions",
    "polish_model": "codebuddy/deepseek-v4.1-flash",
    "polish_api_key": "<OPTIONAL_POLISH_API_KEY>",
    "polish_send_auth": "auto",
    "polish_max_time": 10,
    "polish_max_tokens": 768,
    "polish_temperature": 0.15,
    "polish_reasoning_effort": ""
  }
  ```

## 隐私与安全约束

- **零入库红线**：`contacts_private.tsv`、`my_phrases_private.txt`、`en_user_private.txt`、`*private*`、`*.gram`、`*.userdb/`、`build/`、`sync/`、`installation.yaml`、`user.yaml`、`.DS_Store` 均已被 `.gitignore` 屏蔽且不在同步白名单中。
- **推送前自检**：运行 `./scripts/sync.sh check` 可核对仓库全部文件均在白名单内，并扫描硬编码用户路径、密钥、手机号与邮箱。
- **恢复安全**：`./scripts/sync.sh restore` 仅写入全部白名单文件并维护 `.git/info/exclude`，绝不覆盖或删除本地隐私文件、用户词库与上游跟踪文件。
