#!/bin/bash
# 编译并打包「浮窗待办.app」。只需要 Xcode 命令行工具（xcode-select --install）。
#   ./build.sh            只编译到 build/ 目录
#   ./build.sh install    编译后安装到 /Applications 并重新启动
#   ./build.sh release    编译通用版（Apple 芯片和 Intel 芯片都能用），在 dist/ 里生成可以发布的安装包
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-}"
APP_NAME="浮窗待办"
APP="build/${APP_NAME}.app"
ARCH="$(uname -m)"
SWIFT_FLAGS=(-O -swift-version 5)

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 编译"
if [ "$MODE" = "release" ]; then
    for a in arm64 x86_64; do
        echo "    $a"
        swiftc "${SWIFT_FLAGS[@]}" -target "${a}-apple-macos14.0" -o "build/FloatTodo-$a" Sources/*.swift
    done
    lipo -create build/FloatTodo-arm64 build/FloatTodo-x86_64 -output "$APP/Contents/MacOS/FloatTodo"
    rm build/FloatTodo-arm64 build/FloatTodo-x86_64
else
    swiftc "${SWIFT_FLAGS[@]}" -target "${ARCH}-apple-macos14.0" -o "$APP/Contents/MacOS/FloatTodo" Sources/*.swift
fi

echo "==> 图标"
if [ ! -f Resources/AppIcon.icns ]; then
    ICONSET="build/AppIcon.iconset"
    mkdir -p "$ICONSET"
    swift Tools/make_icon.swift build/icon_1024.png
    for s in 16 32 128 256 512; do
        sips -z "$s" "$s" build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
        d=$((s * 2))
        sips -z "$d" "$d" build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# 每次编译记一个编译号（年月日.时分秒），方便知道装的是哪一版。
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%Y%m%d.%H%M%S)" "$APP/Contents/Info.plist"

# 用本机固定证书签名：这样每次编译出来的应用在系统眼里是同一个，重装后不用重新询问权限
# （比如读取 TimePlanner 的数据）。证书在 Signing/ 里，由 Tools/make_signing_identity.sh 建立。
SIGN_NAME="FloatTodo Local Signing"
SIGN_KEYCHAIN="$PWD/Signing/floattodo-signing.keychain-db"

sign_with_local_identity() {
    [ -f "$SIGN_KEYCHAIN" ] || return 1
    security unlock-keychain -p "" "$SIGN_KEYCHAIN" 2>/dev/null || return 1
    # codesign 只在系统的「钥匙串搜索列表」里找证书，所以签名的这一两秒把它临时加进去，签完立刻恢复原样。
    local before status=0
    before="$(security list-keychains -d user | tr '\n' ' ')"
    trap "security list-keychains -d user -s $before" EXIT INT TERM
    eval "security list-keychains -d user -s $before \"\$SIGN_KEYCHAIN\""
    codesign --force --sign "$SIGN_NAME" --keychain "$SIGN_KEYCHAIN" "$APP" 2>/dev/null || status=$?
    eval "security list-keychains -d user -s $before"
    trap - EXIT INT TERM
    return $status
}

echo "==> 签名"
if sign_with_local_identity; then
    echo "    已用本机固定证书签名（重装后系统不用重新询问权限）"
else
    echo "    没有可用的本机证书（可运行 Tools/make_signing_identity.sh 建一个），改用临时签名"
    codesign --force --sign - "$APP"
fi

echo "==> 自检"
"$APP/Contents/MacOS/FloatTodo" --selftest | tail -1
if [ "$MODE" = "release" ] && arch -x86_64 /usr/bin/true 2>/dev/null; then
    echo "    Intel 版（通过 Rosetta 运行）："
    arch -x86_64 "$APP/Contents/MacOS/FloatTodo" --selftest | tail -1
fi

if [ "$MODE" = "release" ]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
    echo "==> 打包 $VERSION 到 dist/"
    rm -rf dist
    mkdir -p dist
    # 文件名里不带版本号：这样「最新版」的下载链接永远不变，版本号记在发布的标签上。
    # zip：给一行安装命令用，也可以直接下载解压。
    ditto -c -k --sequesterRsrc --keepParent "$APP" dist/FloatTodo.zip
    # dmg：打开后把应用拖进「应用程序」。
    STAGE="build/dmg"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO dist/FloatTodo.dmg >/dev/null
    (cd dist && shasum -a 256 FloatTodo.zip FloatTodo.dmg > SHA256SUMS.txt && cat SHA256SUMS.txt)
    echo "$VERSION" > dist/VERSION
fi

if [ "$MODE" = "install" ]; then
    DEST="/Applications/${APP_NAME}.app"
    echo "==> 安装到 $DEST"
    pkill -x FloatTodo 2>/dev/null || true
    sleep 0.5
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
fi
echo "完成：$APP"
