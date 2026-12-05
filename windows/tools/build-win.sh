#!/bin/sh
# 在 Mac（或 Linux）上打出 Windows 版的压缩包：dist/FloatTodo-<版本>-Windows-x64.zip
# 用的是官方的 Electron Windows 版（先下载到 .cache/，见下面的 ELECTRON_ZIP），只是改个名字、放进浮窗的代码，不重新编译。
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"
ELECTRON_VERSION=45.6.1
ELECTRON_ZIP=".cache/electron-v$ELECTRON_VERSION-win32-x64.zip"
[ -f "$ELECTRON_ZIP" ] || { echo "缺少 $ELECTRON_ZIP（从 https://github.com/electron/electron/releases/tag/v$ELECTRON_VERSION 下载）"; exit 1; }
version=$(python3 -c "import json; print(json.load(open('package.json'))['version'])")
name="FloatTodo-$version-Windows-x64"
out="$here/dist/$name"
rm -rf "$out" "$here/dist/$name.zip"
mkdir -p "$out"
unzip -q "$ELECTRON_ZIP" -d "$out"
mv "$out/electron.exe" "$out/FloatTodo.exe"
rm -f "$out/resources/default_app.asar"
# 界面只有中文：语言包只留中文和英文（Electron 找不到系统语言时用英文），少 40 MB。
find "$out/locales" -name '*.pak' ! -name 'zh-CN.pak' ! -name 'zh-TW.pak' ! -name 'en-US.pak' -delete
app="$out/resources/app"
mkdir -p "$app"
cp package.json "$app/"
cp -R src test assets "$app/"
cp packaging/floattodo packaging/floattodo.cmd packaging/install.cmd packaging/uninstall.cmd packaging/install.ps1 packaging/README.md "$out/"
cp packaging/CLAUDE.md "$out/CLAUDE.md"
# Windows 上的脚本和说明用 CRLF 换行；给 Git Bash 用的 floattodo 保持 LF。
python3 - "$out" <<'PY'
import os, sys
root = sys.argv[1]
for name in ('floattodo.cmd', 'install.cmd', 'uninstall.cmd', 'install.ps1', 'README.md', 'CLAUDE.md'):
    path = os.path.join(root, name)
    data = open(path, 'rb').read().replace(b'\r\n', b'\n').replace(b'\n', b'\r\n')
    open(path, 'wb').write(data)
PY
# 打包（文件名用 UTF-8 标记，Windows 自带的解压认得）。
python3 - "$here/dist" "$name" <<'PY'
import os, sys, zipfile, stat
dist, name = sys.argv[1], sys.argv[2]
root = os.path.join(dist, name)
with zipfile.ZipFile(os.path.join(dist, name + '.zip'), 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for folder, dirs, files in os.walk(root):
        dirs.sort()
        for f in sorted(files):
            if f == '.DS_Store':
                continue
            full = os.path.join(folder, f)
            arc = os.path.relpath(full, dist).replace(os.sep, '/')
            info = zipfile.ZipInfo.from_file(full, arc)
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(full, 'rb') as fh:
                z.writestr(info, fh.read(), compresslevel=9)
PY
ls -la "$here/dist/$name.zip"
