#!/usr/bin/env bash
set -euo pipefail

# Squirrel Rime 非隐私定制配置白名单同步工具
# 仅操作显式白名单文件，绝不触碰任何 *private* 个人数据文件、*.userdb/、*.gram 或上游 rime-ice 跟踪文件。

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DEFAULT_RIME_DIR="$HOME/Library/Rime"
SQUIRREL_BIN="/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"

# 白名单格式：仓库相对路径|Rime目录相对路径|恢复权限
WHITELIST=(
  "default.custom.yaml|default.custom.yaml|0644"
  "rime_ice.custom.yaml|rime_ice.custom.yaml|0644"
  "rime_ice_local.dict.yaml|rime_ice_local.dict.yaml|0644"
  "custom_fix.dict.yaml|custom_fix.dict.yaml|0644"
  "squirrel.custom.yaml|squirrel.custom.yaml|0644"
  "lua/smart_punct.lua|lua/smart_punct.lua|0644"
  "lua/en_prefix_fallback.lua|lua/en_prefix_fallback.lua|0644"
  "lua/en_prefix_autocap.lua|lua/en_prefix_autocap.lua|0644"
  "lua/my_phrases_filter.lua|lua/my_phrases_filter.lua|0644"
  "lua/contacts_translator.lua|lua/contacts_translator.lua|0644"
  "lua/semicolon_hint_filter.lua|lua/semicolon_hint_filter.lua|0644"
  "lua/en_lookup_return.lua|lua/en_lookup_return.lua|0644"
  "lua/ai_fix_processor.lua|lua/ai_fix_processor.lua|0644"
  "lua/ai_fix_filter.lua|lua/ai_fix_filter.lua|0644"
  "scripts/rime-update.sh|rime_update_private.sh|0755"
  "scripts/sync-contacts.swift|sync_contacts_private.swift|0700"
)

# 仓库自身允许跟踪的元文件
REPO_META_FILES=(
  ".gitignore"
  "README.md"
  "scripts/sync.sh"
  "tests/smart_punct_test.lua"
  "tests/ai_fix_processor_test.lua"
)

# 上游 rime-ice 本地 .git/info/exclude 需要登记的条目（*.custom.yaml 与 *private* 已在上游 .gitignore 中）
RIME_GIT_EXCLUDES=(
  "*.gram"
  "*.gram.tmp"
  "rime_ice_local.dict.yaml"
  "custom_fix.dict.yaml"
  "lua/en_prefix_fallback.lua"
  "lua/en_prefix_autocap.lua"
  "lua/contacts_translator.lua"
  "lua/my_phrases_filter.lua"
  "lua/smart_punct.lua"
  "lua/semicolon_hint_filter.lua"
  "lua/en_lookup_return.lua"
  "lua/ai_fix_processor.lua"
  "lua/ai_fix_filter.lua"
)

usage() {
  cat <<'EOF'
用法: ./scripts/sync.sh <命令> [选项]

命令:
  backup    从 Rime 目录按白名单备份非隐私定制文件到本仓库，并执行安全检查
  restore   从本仓库按白名单恢复定制文件到 Rime 目录（不触碰任何隐私数据与用户词库）
  diff      对比本仓库与 Rime 目录中白名单文件的差异
  check     执行仓库文件清单白名单校验与敏感信息扫描

选项:
  --rime-dir <path>   指定 Rime 配置目录（默认: ~/Library/Rime）
  --dry-run           仅预览将要执行的操作，不实际写入文件
  --deploy            仅对 restore 有效：恢复完成后自动执行 Squirrel --build 与 --reload
  -h, --help          显示本帮助
EOF
}

get_file_mode() {
  local target="$1"
  if stat -f "%Lp" "$target" >/dev/null 2>&1; then
    stat -f "%Lp" "$target"
  else
    stat -c "%a" "$target"
  fi
}

normalize_mode() {
  local m="$1"
  printf '%04d' "$((10#$m))"
}

ensure_rime_git_exclude() {
  local rime_dir="$1"
  local dry_run="$2"

  if [ ! -d "$rime_dir/.git" ] && [ ! -f "$rime_dir/.git" ]; then
    echo "  [skip] $rime_dir 不是 Git 仓库，跳过 .git/info/exclude 维护"
    return 0
  fi

  local exclude_file
  exclude_file="$(git -C "$rime_dir" rev-parse --git-path info/exclude 2>/dev/null || true)"
  if [ -z "$exclude_file" ]; then
    return 0
  fi
  case "$exclude_file" in
    /*) ;;
    *) exclude_file="$rime_dir/$exclude_file" ;;
  esac

  local missing=()
  local pattern
  for pattern in "${RIME_GIT_EXCLUDES[@]}"; do
    if [ ! -f "$exclude_file" ] || ! grep -Fqx "$pattern" "$exclude_file"; then
      missing+=("$pattern")
    fi
  done

  if [ "${#missing[@]}" -eq 0 ]; then
    echo "  [ok]   .git/info/exclude 已包含全部自定义排除项"
    return 0
  fi

  if [ "$dry_run" = true ]; then
    echo "  [dry]  将向 $exclude_file 追加 ${#missing[@]} 条排除项: ${missing[*]}"
    return 0
  fi

  mkdir -p "$(dirname "$exclude_file")"
  touch "$exclude_file"
  for pattern in "${missing[@]}"; do
    printf '%s\n' "$pattern" >> "$exclude_file"
    echo "  [add]  .git/info/exclude += $pattern"
  done
}

cmd_backup() {
  local rime_dir="$1"
  local dry_run="$2"

  if [ ! -d "$rime_dir" ]; then
    echo "ERROR: Rime 目录不存在: $rime_dir" >&2
    exit 1
  fi

  echo "==> 白名单备份: $rime_dir -> $REPO_DIR"
  local updated=0
  local unchanged=0
  local missing=0
  local entry repo_rel rime_rel mode src dst repo_mode

  for entry in "${WHITELIST[@]}"; do
    IFS='|' read -r repo_rel rime_rel mode <<< "$entry"
    src="$rime_dir/$rime_rel"
    dst="$REPO_DIR/$repo_rel"

    # 仓库内可执行脚本保持 0755，其余保持 0644
    case "$repo_rel" in
      scripts/*) repo_mode="0755" ;;
      *)         repo_mode="0644" ;;
    esac

    if [ ! -f "$src" ]; then
      echo "  [miss] 源文件不存在: $rime_rel" >&2
      missing=$((missing + 1))
      continue
    fi

    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
      local cur_mode
      cur_mode="$(normalize_mode "$(get_file_mode "$dst")")"
      if [ "$cur_mode" = "$repo_mode" ]; then
        echo "  [same] $repo_rel"
        unchanged=$((unchanged + 1))
        continue
      fi
    fi

    if [ "$dry_run" = true ]; then
      echo "  [dry]  $rime_rel -> $repo_rel (mode $repo_mode)"
    else
      mkdir -p "$(dirname "$dst")"
      install -m "$repo_mode" "$src" "$dst"
      echo "  [copy] $rime_rel -> $repo_rel"
    fi
    updated=$((updated + 1))
  done

  if [ "$missing" -gt 0 ]; then
    echo "ERROR: 有 $missing 个白名单源文件缺失，请检查 $rime_dir。" >&2
    exit 1
  fi

  echo "==> 备份完成：更新 $updated 个，无变化 $unchanged 个。"
  if [ "$dry_run" = false ]; then
    cmd_check
  fi
}

cmd_restore() {
  local rime_dir="$1"
  local dry_run="$2"
  local do_deploy="$3"

  if [ ! -d "$rime_dir" ]; then
    if [ "$dry_run" = true ]; then
      echo "  [dry]  将创建目录: $rime_dir"
    else
      mkdir -p "$rime_dir"
    fi
  fi

  echo "==> 白名单恢复: $REPO_DIR -> $rime_dir"
  echo "    （仅写入白名单文件，不覆盖/删除任何 *private* 隐私数据或 *.userdb/）"
  local updated=0
  local unchanged=0
  local entry repo_rel rime_rel mode src dst

  for entry in "${WHITELIST[@]}"; do
    IFS='|' read -r repo_rel rime_rel mode <<< "$entry"
    src="$REPO_DIR/$repo_rel"
    dst="$rime_dir/$rime_rel"

    if [ ! -f "$src" ]; then
      echo "ERROR: 仓库文件缺失: $repo_rel" >&2
      exit 1
    fi

    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
      local cur_mode
      cur_mode="$(normalize_mode "$(get_file_mode "$dst")")"
      if [ "$cur_mode" = "$mode" ]; then
        echo "  [same] $rime_rel"
        unchanged=$((unchanged + 1))
        continue
      fi
    fi

    if [ "$dry_run" = true ]; then
      echo "  [dry]  $repo_rel -> $rime_rel (mode $mode)"
    else
      mkdir -p "$(dirname "$dst")"
      install -m "$mode" "$src" "$dst"
      echo "  [copy] $repo_rel -> $rime_rel (mode $mode)"
    fi
    updated=$((updated + 1))
  done

  ensure_rime_git_exclude "$rime_dir" "$dry_run"
  echo "==> 恢复完成：更新 $updated 个，无变化 $unchanged 个。"

  if [ "$do_deploy" = true ]; then
    if [ "$dry_run" = true ]; then
      echo "  [dry]  将执行 Squirrel --build 与 --reload"
    else
      if [ ! -x "$SQUIRREL_BIN" ]; then
        echo "ERROR: 未找到鼠须管可执行文件: $SQUIRREL_BIN" >&2
        exit 1
      fi
      echo "==> 编译并热重载鼠须管..."
      (cd "$rime_dir" && "$SQUIRREL_BIN" --build)
      "$SQUIRREL_BIN" --reload
      echo "✅ 鼠须管编译与热重载完成。"
    fi
  fi
}

cmd_diff() {
  local rime_dir="$1"
  local has_diff=0
  local entry repo_rel rime_rel mode src dst

  for entry in "${WHITELIST[@]}"; do
    IFS='|' read -r repo_rel rime_rel mode <<< "$entry"
    src="$REPO_DIR/$repo_rel"
    dst="$rime_dir/$rime_rel"

    if [ ! -f "$dst" ]; then
      echo "[missing in rime] $rime_rel"
      has_diff=1
      continue
    fi
    if ! cmp -s "$src" "$dst"; then
      diff -u "$src" "$dst" || true
      has_diff=1
    fi
  done

  if [ "$has_diff" -eq 0 ]; then
    echo "✅ 全部 ${#WHITELIST[@]} 个白名单文件与 $rime_dir 完全一致。"
    return 0
  fi
  return 1
}

is_allowed_repo_path() {
  local path="$1"
  local item entry repo_rel rime_rel mode
  for item in "${REPO_META_FILES[@]}"; do
    if [ "$path" = "$item" ]; then
      return 0
    fi
  done
  for entry in "${WHITELIST[@]}"; do
    IFS='|' read -r repo_rel rime_rel mode <<< "$entry"
    if [ "$path" = "$repo_rel" ]; then
      return 0
    fi
  done
  return 1
}

cmd_check() {
  echo "==> 执行仓库安全与白名单检查..."
  local failures=0
  local files=()
  local f

  while IFS= read -r f; do
    [ -n "$f" ] && files+=("$f")
  done < <(
    {
      git -C "$REPO_DIR" ls-files
      git -C "$REPO_DIR" ls-files --others --exclude-standard
    } | sort -u
  )

  # 1. 文件路径黑名单 & 白名单校验
  for f in "${files[@]+"${files[@]}"}"; do
    case "$f" in
      *private*|*.gram|*.gram.tmp|*.userdb*|build/*|sync/*|installation.yaml|user.yaml|*.tsv|*.csv|*.bin|*.db|.DS_Store|*/.DS_Store|.env|.env.*|*.pem|*.key)
        echo "  [FAIL] 检测到禁止入库的文件路径: $f" >&2
        failures=$((failures + 1))
        continue
        ;;
    esac
    if ! is_allowed_repo_path "$f"; then
      echo "  [FAIL] 检测到不在白名单中的文件: $f" >&2
      failures=$((failures + 1))
    fi
  done

  # 2. 敏感内容扫描（扫描除本校验脚本外的全部文件）
  local scan_files=()
  for f in "${files[@]+"${files[@]}"}"; do
    if [ "$f" != "scripts/sync.sh" ] && [ -f "$REPO_DIR/$f" ]; then
      scan_files+=("$REPO_DIR/$f")
    fi
  done

  if [ "${#scan_files[@]}" -gt 0 ]; then
    if grep -nE '/Users/[A-Za-z0-9._-]+/' "${scan_files[@]}" >/dev/null 2>&1; then
      echo "  [FAIL] 检测到硬编码用户主目录路径:" >&2
      grep -nE '/Users/[A-Za-z0-9._-]+/' "${scan_files[@]}" >&2
      failures=$((failures + 1))
    fi
    if grep -nE '(ghp_|gho_|github_pat_|sk-[A-Za-z0-9]{20,}|BEGIN [A-Z ]*PRIVATE KEY)' "${scan_files[@]}" >/dev/null 2>&1; then
      echo "  [FAIL] 检测到疑似密钥或令牌:" >&2
      grep -nE '(ghp_|gho_|github_pat_|sk-[A-Za-z0-9]{20,}|BEGIN [A-Z ]*PRIVATE KEY)' "${scan_files[@]}" >&2
      failures=$((failures + 1))
    fi
    if grep -nE '(^|[^0-9])1[3-9][0-9]{9}([^0-9]|$)' "${scan_files[@]}" >/dev/null 2>&1; then
      echo "  [FAIL] 检测到疑似手机号:" >&2
      grep -nE '(^|[^0-9])1[3-9][0-9]{9}([^0-9]|$)' "${scan_files[@]}" >&2
      failures=$((failures + 1))
    fi
    if grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "${scan_files[@]}" >/dev/null 2>&1; then
      echo "  [FAIL] 检测到疑似邮箱地址:" >&2
      grep -nE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "${scan_files[@]}" >&2
      failures=$((failures + 1))
    fi
  fi

  if [ "$failures" -gt 0 ]; then
    echo "❌ 安全检查未通过（共 $failures 项问题），禁止推送！" >&2
    exit 1
  fi

  echo "✅ 安全检查通过：共 ${#files[@]} 个白名单文件，无隐私数据、无敏感信息、无二进制产物。"
}

main() {
  if [ "$#" -lt 1 ]; then
    usage >&2
    exit 1
  fi

  local subcmd="$1"
  shift

  if [ "$subcmd" = "-h" ] || [ "$subcmd" = "--help" ]; then
    usage
    exit 0
  fi

  local rime_dir="$DEFAULT_RIME_DIR"
  local dry_run=false
  local do_deploy=false

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --rime-dir)
        shift
        if [ "$#" -eq 0 ]; then
          echo "ERROR: --rime-dir 需要指定路径" >&2
          exit 1
        fi
        rime_dir="$1"
        ;;
      --dry-run)
        dry_run=true
        ;;
      --deploy)
        do_deploy=true
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        echo "ERROR: 未知参数: $1" >&2
        usage >&2
        exit 1
        ;;
    esac
    shift
  done

  case "$subcmd" in
    backup)  cmd_backup "$rime_dir" "$dry_run" ;;
    restore) cmd_restore "$rime_dir" "$dry_run" "$do_deploy" ;;
    diff)    cmd_diff "$rime_dir" ;;
    check)   cmd_check ;;
    *)
      echo "ERROR: 未知命令: $subcmd" >&2
      usage >&2
      exit 1
      ;;
  esac
}

main "$@"
