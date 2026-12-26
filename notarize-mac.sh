#!/bin/bash
# 可选发行流程。仅对已构建应用的副本重签名并提交 Apple 公证。
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "$1" >&2; exit 1; }
identity=${PALMDECK_DEVELOPER_ID_SHA1:-}
profile=${PALMDECK_NOTARY_PROFILE:-}
[[ "$identity" =~ ^[0-9A-Fa-f]{40}$ && -n "$profile" ]] ||
  fail "请明确指定 PALMDECK_DEVELOPER_ID_SHA1 和 PALMDECK_NOTARY_PROFILE。未签名或提交。"

version=$(plutil -extract CFBundleShortVersionString raw mac/Info.plist)
original="build/$version/PalmDeck.app"
out="build/notarized/$version"
archive="PalmDeck-$version-macOS-universal-notarized.zip"
[[ ! -e "$out" ]] || fail "公证包目录已存在，停止以防覆盖。"
cmp mac/Info.plist "$original/Contents/Info.plist"
lipo "$original/Contents/MacOS/PalmDeck" -verify_arch arm64 x86_64
codesign --verify --strict --all-architectures -R='identifier "dev.palmdeck.home"' "$original"

# 先确认本机有指定签名身份、已配置的凭据可用于公证。不得回退到本地签名。
security find-identity -v -p codesigning | awk -v pin="$identity" '
  toupper($2) == toupper(pin) && $3 == "\"Developer" && $4 == "ID" && $5 == "Application:" { found = 1 }
  END { exit !found }
' || fail "找不到有效且与指定指纹匹配的 Developer ID Application 签名身份。"
xcrun notarytool history --keychain-profile "$profile" --output-format plist >/dev/null

stage=$(mktemp -d "$PWD/build/.notary.XXXXXXXX")
trap 'rm -r "$stage"' EXIT
app="$stage/PalmDeck.app"
ditto "$original" "$app"
codesign --force --sign "$identity" --options runtime --timestamp "$app"
# 同时核对证书指纹与 Apple Developer ID 证书链（Apple TN3127）。
requirement='identifier "dev.palmdeck.home" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
requirement+=" and certificate leaf = H\"$identity\""
codesign --verify --strict --all-architectures -R="$requirement" "$app"
ditto -c -k --keepParent "$app" "$stage/submission.zip"
xcrun notarytool submit "$stage/submission.zip" --keychain-profile "$profile" \
  --wait --output-format plist > "$stage/result.plist"
submission=$(plutil -extract id raw "$stage/result.plist")
echo "Apple 公证请求 $submission"
[[ "$(plutil -extract status raw "$stage/result.plist")" == Accepted ]] ||
  fail "Apple 尚未接受公证。请使用 notarytool log 查看该请求。"

xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --strict --all-architectures -R="$requirement" "$app"
ditto -c -k --keepParent "$app" "$stage/$archive"
(cd "$stage" && shasum -a 256 "$archive" > SHA256SUMS)
mkdir -p build/notarized
mkdir "$out"
mv "$stage/$archive" "$stage/SHA256SUMS" "$out/"
echo "$out/$archive"
cat "$out/SHA256SUMS"
