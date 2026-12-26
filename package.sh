#!/bin/bash
# 只打包已验证的应用，不重新编译或签名，也不上传。
set -euo pipefail
cd "$(dirname "$0")"
version=$(plutil -extract CFBundleShortVersionString raw mac/Info.plist)
app="build/$version/PalmDeck.app"
android_version=$(xmllint --xpath 'string(/manifest/@*[local-name()="versionName"])' app/src/main/AndroidManifest.xml)
apk="PalmDeck-$android_version.apk"
archive="PalmDeck-$version-macOS-universal.zip"
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
test "$(.tools/aapt2 dump badging "build/$apk" | awk -F"'" '/^package:/ {print $6}')" = "$android_version"
tests/check-upgrade.sh "build/$apk"
lipo "$app/Contents/MacOS/PalmDeck" -verify_arch arm64 x86_64
codesign --verify --strict --all-architectures --verbose "$app"
if [[ -f .tools/signing/mac.sha1 ]]; then
  pin=$(cat .tools/signing/mac.sha1)
  [[ "$pin" =~ ^[0-9a-fA-F]{40}$ ]]
  codesign --verify --strict --all-architectures -R="identifier \"dev.palmdeck.home\" and certificate leaf = H\"$pin\"" "$app"
fi
stage=$(mktemp -d "$PWD/build/.package.XXXXXXXX")
trap 'rm -r "$stage"' EXIT
cp "build/$apk" LICENSE "$stage/"
(cd "build/$version" && zip -Xqr "$stage/$archive" PalmDeck.app -x '*/.DS_Store')
(cd "$stage" && shasum -a 256 "$apk" "$archive" > SHA256SUMS)
out="build/release/$version"
mkdir -p "$out"
mv "$stage/"* "$out/"
cat "$out/SHA256SUMS"
