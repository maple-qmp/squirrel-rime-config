#!/usr/bin/env bash
set -euo pipefail

RIME_DIR="$HOME/Library/Rime"
SQUIRREL="/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"
GRAM_FILE="$RIME_DIR/wanxiang-lts-zh-hans.gram"
GRAM_URL="https://github.com/amzxyz/rime-wanxiang-data/releases/download/LTS/wanxiang-lts-zh-hans.gram"
GRAM_API="https://api.github.com/repos/amzxyz/RIME-LMDG/releases/tags/LTS"
CONTACTS_SCRIPT="$RIME_DIR/sync_contacts_private.swift"
CONTACTS_FILE="$RIME_DIR/contacts_private.tsv"

UPDATE_GRAM=false
UPDATE_CONTACTS=false
FORCE_DEPLOY=false
CHANGED=false

usage() {
  cat <<'EOF'
用法: rime-update [选项]
  (无参数)      拉取最新雾凇拼音（rime-ice）词库，有变更时编译并热重载鼠须管
  --gram        同时检查并更新万象中文语言模型（wanxiang-lts-zh-hans.gram）
  --contacts    同时同步 macOS 通讯录姓名与电话号码
  --all         执行以上全部更新（词库 + 万象模型 + 通讯录）
  -f, --force   即使未检测到更新，也强制执行编译与热重载
  -h, --help    显示本帮助
EOF
}

for arg in "$@"; do
  case "$arg" in
    --gram)     UPDATE_GRAM=true ;;
    --contacts) UPDATE_CONTACTS=true ;;
    --all)      UPDATE_GRAM=true; UPDATE_CONTACTS=true ;;
    -f|--force) FORCE_DEPLOY=true ;;
    -h|--help)  usage; exit 0 ;;
    *)          echo "未知参数: $arg" >&2; usage >&2; exit 1 ;;
  esac
done

echo "==> [1] 更新雾凇拼音（rime-ice）..."
OLD_HEAD=$(git -C "$RIME_DIR" rev-parse HEAD)
git -C "$RIME_DIR" pull --ff-only --no-rebase
NEW_HEAD=$(git -C "$RIME_DIR" rev-parse HEAD)
if [ "$OLD_HEAD" != "$NEW_HEAD" ]; then
  echo "    雾凇拼音已更新（${OLD_HEAD:0:7} -> ${NEW_HEAD:0:7}）。"
  CHANGED=true
fi

if [ "$UPDATE_GRAM" = true ]; then
  echo "==> [2] 检查万象语言模型（wanxiang-lts-zh-hans.gram）..."
  REMOTE_SIZE=$(curl -fsSL "$GRAM_API" | ruby -rjson -e 'd=JSON.parse(STDIN.read); a=d["assets"].find{|x| x["name"]=="wanxiang-lts-zh-hans.gram"}; puts a ? a["size"] : ""')
  LOCAL_SIZE=$( [ -f "$GRAM_FILE" ] && stat -f "%z" "$GRAM_FILE" || echo "0" )
  if [ -n "$REMOTE_SIZE" ] && [ "$REMOTE_SIZE" = "$LOCAL_SIZE" ]; then
    echo "    万象语言模型已是最新（${LOCAL_SIZE} 字节），跳过下载。"
  else
    echo "    发现新版本，开始下载万象语言模型..."
    curl -fL --retry 3 --progress-bar -o "${GRAM_FILE}.tmp" "$GRAM_URL"
    mv "${GRAM_FILE}.tmp" "$GRAM_FILE"
    echo "    万象语言模型更新完成。"
    CHANGED=true
  fi
fi

if [ "$UPDATE_CONTACTS" = true ]; then
  echo "==> [3] 同步 macOS 通讯录..."
  if [ -x "$CONTACTS_SCRIPT" ]; then
    OLD_CONTACTS_HASH=$( [ -f "$CONTACTS_FILE" ] && shasum -a 256 "$CONTACTS_FILE" | awk '{print $1}' || echo "" )
    "$CONTACTS_SCRIPT"
    NEW_CONTACTS_HASH=$( [ -f "$CONTACTS_FILE" ] && shasum -a 256 "$CONTACTS_FILE" | awk '{print $1}' || echo "" )
    if [ "$OLD_CONTACTS_HASH" != "$NEW_CONTACTS_HASH" ]; then
      CHANGED=true
    else
      echo "    通讯录无内容变更。"
    fi
  else
    echo "    未找到 $CONTACTS_SCRIPT，跳过。"
  fi
fi

if [ "$CHANGED" = true ] || [ "$FORCE_DEPLOY" = true ]; then
  echo "==> 编译 Rime 方案与词库..."
  (cd "$RIME_DIR" && "$SQUIRREL" --build)

  echo "==> 热重载鼠须管..."
  "$SQUIRREL" --reload

  echo "✅ Rime 雾凇拼音更新并部署完成！"
else
  echo "⏭️  未检测到词库、语言模型或通讯录变更，跳过编译与热重载。（如需强制重新部署，请使用 --force）"
fi
