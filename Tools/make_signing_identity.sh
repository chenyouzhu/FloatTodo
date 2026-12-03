#!/bin/bash
# 建一个只给「浮窗待办」签名用的本机证书。
#
# 为什么需要：不带证书的「临时签名」每次编译出来的身份都不一样，系统就把新装的版本当成
# 另一个应用，之前允许过的权限（比如读取 TimePlanner 的数据）要重新问一遍。
# 用同一张证书签名，身份就固定了，重装后权限还在。
#
# 做了什么：自己签发一张只能用来给代码签名的证书，连同私钥放进 Signing/ 文件夹里
# 一个单独的钥匙串文件。不动登录钥匙串，不改系统的钥匙串列表，不需要任何密码
# （这个钥匙串文件的密码是空的，靠文件夹权限保护，只有本机当前用户能读）。
# 已经建过的话什么都不做。想作废重来：删掉 Signing/ 文件夹再运行一次。
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="FloatTodo Local Signing"
DIR="$PWD/Signing"
KEYCHAIN="$DIR/floattodo-signing.keychain-db"

if [ -f "$KEYCHAIN" ]; then
    echo "已经有签名证书：$KEYCHAIN"
    exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

# 证书有效期 20 年。
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key8.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl rsa -in "$TMP/key8.pem" -out "$TMP/key.pem" 2>/dev/null

SEARCH_BEFORE="$(security list-keychains -d user | tr '\n' ' ')"

security create-keychain -p "" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"          # 不自动上锁
security unlock-keychain -p "" "$KEYCHAIN"
security import "$TMP/key.pem" -k "$KEYCHAIN" -T /usr/bin/codesign >/dev/null
security import "$TMP/cert.pem" -k "$KEYCHAIN" >/dev/null
# 允许 codesign 直接使用这把私钥，不弹窗询问。
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" >/dev/null

# 这个钥匙串只给编译脚本用。如果系统顺手把它加进了钥匙串搜索列表，就恢复成原来的样子。
if [ "$(security list-keychains -d user | tr '\n' ' ')" != "$SEARCH_BEFORE" ]; then
    eval "security list-keychains -d user -s $SEARCH_BEFORE"
fi

chmod 600 "$KEYCHAIN"
echo "已建好签名证书「$NAME」：$KEYCHAIN"
