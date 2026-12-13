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
| `squirrel.custom.yaml` | `squirrel.custom.yaml` | 前端补丁：原生 macOS 横排毛玻璃外观及终端/浏览器/Telegram 排版兼容 |
| `lua/smart_punct.lua` | `lua/smart_punct.lua` | 前文语境智能 `.`/`。` 与 `/`/`、`，支持 AI 斜杠命令实时直通 |
| `lua/en_prefix_fallback.lua` | `lua/en_prefix_fallback.lua` | `;` 英文前缀词库外生词兜底、自动记忆至 `en_user_private.txt` 与 `;`/`abc` 双模式实时前缀补全 |
| `lua/en_prefix_autocap.lua` | `lua/en_prefix_autocap.lua` | `;` 英文前缀自动大小写补齐与 `abc` 混输模式生词补全排序协调 |
| `lua/semicolon_hint_filter.lua` | `lua/semicolon_hint_filter.lua` | 为单按 `;` 产出的全角（`；`）/半角（`;`）候选项添加 `全角` / `半角` 提示注释 |
| `lua/en_lookup_return.lua` | `lua/en_lookup_return.lua` | `;` 英文模式下按回车直接上屏当前高亮候选项（不回退为原始 `;xxx` 编码） |
| `lua/ai_fix_processor.lua` | `lua/ai_fix_processor.lua` | 按需本地 AI 纠偏处理器：`Alt+Return` 调用本机 `omlx` + `NexIME v2`（`<= 500 ms` 静默降级） |
| `lua/ai_fix_filter.lua` | `lua/ai_fix_filter.lua` | 按需本地 AI 纠偏滤镜：仅在当前组词触发命中时将 AI 结果置顶第 1 候选项（标记 `✦AI`）、保留 preedit 并去重 |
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

### 6. 按需本地 AI 纠偏（`omlx` + `NexIME v2`）

- **触发方式**：中文全拼输入过程中（`abc` 态），按下 `Alt+Return` 调用本机回环地址 `127.0.0.1:18088` 的 `omlx`（`nexime-qwen3-0.6b-pinyin-v2-mlx`），将 AI 重排结果置顶为第 1 候选（带 `✦AI` 标记）。日常普通打字零触发、零延迟；`;` 英文模式与 `dh` 查电话模式自动跳过。
- **故障静默降级**：当 `omlx` 服务未启动、鉴权失败或响应超过 `500 ms` 时，自动静默保留原候选，不卡顿或中断输入。
- **启停本地服务**：
  ```bash
  brew services start jundot/omlx/omlx
  brew services stop jundot/omlx/omlx
  ```
- **本地鉴权配置（不入库）**：配置优先级为 `~/Library/Rime/ai_fix_private.json`（`0600`）> 环境变量 `RIME_AI_FIX_*` > `rime_ice.custom.yaml`（`ai_fix` 非敏感配置）> `~/.omlx/settings.json`。如需独立配置，可在本地创建 `~/Library/Rime/ai_fix_private.json` 并执行 `chmod 600 ~/Library/Rime/ai_fix_private.json`：
  ```json
  {
    "endpoint": "http://127.0.0.1:18088/v1/completions",
    "model": "nexime-qwen3-0.6b-pinyin-v2-mlx",
    "api_key": "<YOUR_OMLX_API_KEY>"
  }
  ```

## 隐私与安全约束

- **零入库红线**：`contacts_private.tsv`、`my_phrases_private.txt`、`en_user_private.txt`、`*private*`、`*.gram`、`*.userdb/`、`build/`、`sync/`、`installation.yaml`、`user.yaml`、`.DS_Store` 均已被 `.gitignore` 屏蔽且不在同步白名单中。
- **推送前自检**：运行 `./scripts/sync.sh check` 可核对仓库全部文件均在白名单内，并扫描硬编码用户路径、密钥、手机号与邮箱。
- **恢复安全**：`./scripts/sync.sh restore` 仅写入全部白名单文件并维护 `.git/info/exclude`，绝不覆盖或删除本地隐私文件、用户词库与上游跟踪文件。
