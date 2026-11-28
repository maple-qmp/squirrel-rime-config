#!/usr/bin/env bash
set -euo pipefail

RIME_DIR="$HOME/Library/Rime"
SQUIRREL="/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"
GRAM_FILE="$RIME_DIR/wanxiang-lts-zh-hans.gram"
GRAM_URL="https://github.com/amzxyz/rime-wanxiang-data/releases/download/LTS/wanxiang-lts-zh-hans.gram"
GRAM_API="https://api.github.com/repos/amzxyz/RIME-LMDG/releases/tags/LTS"
CONTACTS_SCRIPT="$RIME_DIR/sync_contacts_private.swift"

UPDATE_GRAM=false
UPDATE_CONTACTS=false

usage() {
  cat <<'EOF'
用法: rime-update [选项]
  (无参数)      拉取最新雾凇拼音（rime-ice）词库，编译并热重载鼠须管
  --gram        同时检查并更新万象中文语言模型（wanxiang-lts-zh-hans.gram）
  --contacts    同时同步 macOS 通讯录姓名与电话号码
  --all         执行以上全部更新（词库 + 万象模型 + 通讯录）
  -h, --help    显示本帮助
EOF
}

for arg in "$@"; do
  case "$arg" in
    --gram)     UPDATE_GRAM=true ;;
    --contacts) UPDATE_CONTACTS=true ;;
    --all)      UPDATE_GRAM=true; UPDATE_CONTACTS=true ;;
    -h|--help)  usage; exit 0 ;;
    *)          echo "未知参数: $arg" >&2; usage >&2; exit 1 ;;
  esac
done

echo "==> [1] 更新雾凇拼音（rime-ice）..."
git -C "$RIME_DIR" pull --ff-only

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
  fi
fi

if [ "$UPDATE_CONTACTS" = true ]; then
  echo "==> [3] 同步 macOS 通讯录..."
  if [ -x "$CONTACTS_SCRIPT" ]; then
    "$CONTACTS_SCRIPT"
  else
    echo "    未找到 $CONTACTS_SCRIPT，跳过。"
  fi
fi

echo "==> 编译 Rime 方案与词库..."
(cd "$RIME_DIR" && "$SQUIRREL" --build)

echo "==> 热重载鼠须管..."
"$SQUIRREL" --reload

echo "✅ Rime 雾凇拼音更新并部署完成！"
