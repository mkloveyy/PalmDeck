#!/bin/bash
# macOS + JDK 21. Build against Android 35 with AOSP's standalone tools.
set -euo pipefail
cd "$(dirname "$0")"
if [[ -n ${JAVA_HOME:-} ]]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
sign=.tools/signing
mkdir -p .tools build
if [[ $# == 1 && $1 == --init-key ]]; then
  if [[ -e "$sign/palmdeck.p12" || -e "$sign/password" || -e "$sign/android.sha256" ]] ||
     compgen -G 'build/PalmDeck*.apk' >/dev/null; then
    echo "检测到原密钥、签名记录或旧 APK，已拒绝创建新密钥。请保留原签名。" >&2
    exit 1
  fi
  (
    umask 077
    mkdir -p "$sign"
    openssl rand -hex 32 > "$sign/password"
    keytool -genkeypair -alias palmdeck -keyalg RSA -keysize 3072 -validity 10000 \
      -dname "CN=PalmDeck Android" -storetype PKCS12 -keystore "$sign/palmdeck.p12" \
      -storepass:file "$sign/password" -noprompt
    keytool -exportcert -alias palmdeck -keystore "$sign/palmdeck.p12" -storepass:file "$sign/password" |
      shasum -a 256 | awk '{print $1}' > "$sign/android.sha256"
  )
elif [[ $# != 0 ]]; then
  echo "用法：./build.sh [--init-key]" >&2
  exit 1
fi
if [[ ! -s "$sign/palmdeck.p12" || ! -s "$sign/password" || ! -s "$sign/android.sha256" ]]; then
  echo "缺少签名材料。首次构建运行 ./build.sh --init-key，升级请恢复 .tools/signing 备份。" >&2
  exit 1
fi

fetch_tool() {
  local rev=3af7c93524be6f51e092b87b17f009f13ee98b43 file=".tools/${1##*/}"
  if [[ ! -f "$file" ]]; then
    curl -fsSL --retry 2 "https://android.googlesource.com/platform/prebuilts/sdk/+/$rev/$1?format=TEXT" |
      base64 -D > "$file.part"
    echo "$2  $file.part" | shasum -a 256 -c -
    mv "$file.part" "$file"
  fi
  echo "$2  $file" | shasum -a 256 -c --quiet -
}
fetch_tool tools/darwin/bin/NOTICE.txt e8f74ac33b5abad4656adfb1756793362f731463e61ff461aa8b40b4440d4ab1
fetch_tool tools/darwin/bin/aapt2 3c5920804724dfe9a43e0dbf1f5b5dcbf08c4a2e829bebdaa04d38bfe7d7ada4
fetch_tool tools/darwin/bin/zipalign 233b16da1b10d97d637845e707cf9a7ec6144684e72220fe13716c9171e91fdd
fetch_tool tools/darwin/lib/apksigner.jar 9469c60e5e40fc5c44a2f2338509cb6600cdf065e9b50f9fa3ca6c5be5bae6a9
fetch_tool tools/darwin/lib/d8.jar 875fab053a6d1bce99751d7a529fa7f80e408550275a2919d76fa4cea56d5819
fetch_tool 35/public/android.jar ee568219aa3754977207a8fd849fdbf3a299658dd26dd0907d39ca830587f8aa
chmod +x .tools/aapt2 .tools/zipalign

src=app/src/main
stage=$(mktemp -d build/.stage.XXXXXXXX)
trap 'rm -r "$stage"' EXIT
mkdir -p "$stage"/{generated,classes,dex}
.tools/aapt2 compile --dir "$src/res" -o "$stage/resources.zip"
.tools/aapt2 link -I .tools/android.jar --manifest "$src/AndroidManifest.xml" \
  --java "$stage/generated" -o "$stage/package.apk" "$stage/resources.zip"
find "$src/java" "$stage/generated" -name '*.java' > "$stage/sources"
javac --release 11 -encoding UTF-8 -classpath .tools/android.jar -d "$stage/classes" @"$stage/sources"
launcher=$(.tools/aapt2 dump badging "$stage/package.apk" | awk -F"'" '/^launchable-activity:/ {print $2}')
[[ -f "$stage/classes/${launcher//.//}.class" ]] || { echo "未编译出启动 Activity $launcher" >&2; exit 1; }
jar cf "$stage/classes.jar" -C "$stage/classes" .
java -cp .tools/d8.jar com.android.tools.r8.D8 --lib .tools/android.jar \
  --min-api 28 --output "$stage/dex" "$stage/classes.jar"
# Keep the DEX timestamp consistent with aapt2's resource entries.
TZ=UTC touch -t 198001010000 "$stage/dex/classes.dex"
TZ=UTC zip -Xqj "$stage/package.apk" "$stage/dex/classes.dex"
.tools/zipalign 4 "$stage/package.apk" "$stage/aligned.apk"

java -jar .tools/apksigner.jar sign --ks "$sign/palmdeck.p12" --ks-pass "file:$sign/password" \
  --v4-signing-enabled false --out "$stage/PalmDeck.apk" "$stage/aligned.apk"
.tools/zipalign -c 4 "$stage/PalmDeck.apk"
tests/check-upgrade.sh "$stage/PalmDeck.apk"
mv "$stage/PalmDeck.apk" build/PalmDeck.apk
version=$(.tools/aapt2 dump badging build/PalmDeck.apk | awk -F"'" '/^package:/ {print $6}')
cp build/PalmDeck.apk "build/PalmDeck-$version.apk"
shasum -a 256 build/PalmDeck.apk
