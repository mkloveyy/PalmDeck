#!/bin/bash
# 只允许同包名、同签名且版本不回退的构建覆盖旧版。
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -n ${JAVA_HOME:-} ]]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
apk=${1:-build/PalmDeck.apk}
expected=$(cat .tools/signing/android.sha256)
cert=$(java -jar .tools/apksigner.jar verify --print-certs "$apk" |
  awk '/^Signer #[0-9]+ certificate SHA-256 digest:/ {print $NF}')
if [[ ! "$expected" =~ ^[a-f0-9]{64}$ || "$cert" != "$expected" ]]; then
  echo "签名证书与已安装的 PalmDeck 不一致，停止打包。" >&2
  exit 1
fi
package_info() {
  .tools/aapt2 dump badging "$1" | awk -F"'" '/^package:/ {print $2, $4}'
}
read -r package code <<<"$(package_info "$apk")"
if [[ "$package" != dev.palmdeck || ! "$code" =~ ^[0-9]+$ ]]; then
  echo "PalmDeck 包名或版本号异常，停止打包。" >&2
  exit 1
fi
minimum=1
for previous in build/PalmDeck*.apk; do
  [[ -f "$previous" && ! "$previous" -ef "$apk" ]] || continue
  read -r name version <<<"$(package_info "$previous")"
  if [[ "$name" == "$package" && "$version" =~ ^[0-9]+$ && "$version" -gt "$minimum" ]]; then
    minimum=$version
  fi
done
if ((code < minimum)); then
  echo "不能将 versionCode 从 $minimum 降至 ${code}，停止打包。" >&2
  exit 1
fi
echo "升级校验通过，$package 版本号 ${code}，签名证书与本地记录一致。"
