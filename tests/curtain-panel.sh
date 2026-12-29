#!/bin/bash
# 在有图形桌面的 Mac 上单独运行。只启动以下测试包，不能改为调用生产版遮罩。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/test build/swift-cache
out=$(mktemp -d build/test/curtain.XXXXXXXX)
app="$out/CurtainTest.app"
mkdir -p "$app/Contents/MacOS"
sed 's/dev.palmdeck.home/dev.palmdeck.tests.curtain/g' mac/Info.plist > "$app/Contents/Info.plist"
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
    mac/PrivacyCurtain.swift tests/CurtainPanelTest.swift -o "$out/probe"
cp "$out/probe" "$app/Contents/MacOS/PalmDeck"
codesign --force --sign - "$app"
"$out/probe"
