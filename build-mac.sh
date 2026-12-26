#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=$(plutil -extract CFBundleShortVersionString raw mac/Info.plist)
minimum=$(plutil -extract LSMinimumSystemVersion raw mac/Info.plist)
dest="build/$version/PalmDeck.app"
mkdir -p "build/$version" build/swift-cache
stage=$(mktemp -d build/.mac.XXXXXXXX)
trap 'rm -r "$stage"' EXIT
app="$stage/PalmDeck.app"
mkdir -p "$app/Contents/MacOS"
plutil -lint mac/Info.plist
cp mac/Info.plist "$app/Contents/Info.plist"
for arch in arm64 x86_64; do
  mkdir "$stage/$arch"
  swiftc -parse-as-library -swift-version 5 -target "$arch-apple-macosx$minimum" -O \
    -module-cache-path build/swift-cache mac/*.swift -o "$stage/$arch/PalmDeck"
done
lipo -create "$stage/arm64/PalmDeck" "$stage/x86_64/PalmDeck" -output "$app/Contents/MacOS/PalmDeck"
identity=${PALMDECK_SIGN_IDENTITY:--}
pin=
if [[ -e .tools/signing/mac.sha1 ]]; then
  pin=$(cat .tools/signing/mac.sha1)
  [[ "$pin" =~ ^[0-9a-fA-F]{40}$ ]] || { echo "无效的 Mac 签名证书指纹" >&2; exit 1; }
  identity=$pin
fi
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --strict --all-architectures --verbose "$app"
if [[ -n "$pin" ]]; then
  codesign --verify --strict --all-architectures -R="identifier \"dev.palmdeck.home\" and certificate leaf = H\"$pin\"" "$app"
fi
if [[ -e "$dest" ]]; then mv "$dest" "$stage/previous.app"; fi
mv "$app" "$dest"
echo "$dest"
