#!/bin/bash
# 「浮窗待办」一行安装：下载最新的安装包，放进「应用程序」并打开。
# 用法：curl -fsSL https://raw.githubusercontent.com/chenyouzhu/FloatTodo/main/install.sh | bash
# 可以用环境变量改动行为：
#   FLOATTODO_ZIP_URL   安装包（zip）的下载地址（默认是 GitHub 上的最新版）
#   FLOATTODO_DEST      装到哪个文件夹（默认 /Applications，没有权限时用 ~/Applications）
#   FLOATTODO_NO_LAUNCH 设为 1 时装完不自动打开
set -euo pipefail

ZIP_URL="${FLOATTODO_ZIP_URL:-https://github.com/chenyouzhu/FloatTodo/releases/latest/download/FloatTodo.zip}"
APP_NAME="浮窗待办.app"

if [ "$(uname -s)" != "Darwin" ]; then
    echo "浮窗待办只能在 macOS 上用。" >&2
    exit 1
fi
SYSTEM="$(sw_vers -productVersion)"
if [ "${SYSTEM%%.*}" -lt 14 ]; then
    echo "需要 macOS 14 或更新的系统（这台是 $SYSTEM）。" >&2
    exit 1
fi

DEST="${FLOATTODO_DEST:-/Applications}"
if [ ! -w "$DEST" ] && [ -z "${FLOATTODO_DEST:-}" ]; then
    DEST="$HOME/Applications"
fi
mkdir -p "$DEST"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> 下载"
curl -fL --progress-bar "$ZIP_URL" -o "$TMP/FloatTodo.zip"
if ! ditto -x -k "$TMP/FloatTodo.zip" "$TMP/unpacked" 2>/dev/null; then
    echo "安装包打不开（可能下载不完整），没有安装。" >&2
    exit 1
fi
if [ ! -d "$TMP/unpacked/$APP_NAME" ]; then
    echo "安装包里没有找到「$APP_NAME」，没有安装。" >&2
    exit 1
fi
# 下载不完整或被改动过的包，签名校验通不过，就不装。
if ! codesign --verify --strict "$TMP/unpacked/$APP_NAME" 2>/dev/null; then
    echo "安装包校验没有通过（可能下载不完整），没有安装。" >&2
    exit 1
fi

echo "==> 安装到 $DEST"
if [ -d "$DEST/$APP_NAME" ]; then
    # 已经装过：先退出正在运行的这一份旧版，再换成新的。
    pkill -f "$DEST/$APP_NAME/Contents/MacOS/FloatTodo" 2>/dev/null || true
    sleep 0.5
    rm -rf "${DEST:?}/$APP_NAME"
fi
mv "$TMP/unpacked/$APP_NAME" "$DEST/"

if [ "${FLOATTODO_NO_LAUNCH:-0}" != "1" ]; then
    open "$DEST/$APP_NAME"
fi
echo "装好了：$DEST/$APP_NAME"
echo "你的待办保存在 ~/Library/Application Support/FloatTodo/，重装和升级都不会动它。"
