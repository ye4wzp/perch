#!/bin/bash
# Builds Perch.app into build/. Universal when both slices are available.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/Perch.app"

if ! swift build -c release --arch arm64 --arch x86_64 2>/dev/null; then
    echo "universal build unavailable, falling back to native arch"
    swift build -c release
    BIN="$(swift build -c release --show-bin-path)/Perch"
else
    BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Perch"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Perch"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

# A fixed identity keeps TCC grants across rebuilds; ad-hoc changes the code
# signature every build, which silently invalidates accessibility permission.
# Match only numbered certificate lines: with no certificates the command prints
# "0 valid identities found", whose second field is the word "valid".
IDENTITY="${PERCH_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/^ *[0-9]+\)/ {print $2; exit}')}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="-"
    echo "提示：没有可用签名证书，回退到 ad-hoc —— 每次重建都要重新授予辅助功能权限"
fi
codesign --force --sign "$IDENTITY" "$APP"

echo "built $APP"
