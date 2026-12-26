#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v tailscale >/dev/null; then
  echo "未找到 Tailscale 命令行工具，请手动发送 build/PalmDeck.apk。"
  exit 1
fi
phone=$(defaults read dev.palmdeck.home phoneIP 2>/dev/null || true)
if [[ ! "$phone" =~ ^100\.[0-9]{2,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
  echo "请先在 Mac 端填好手机的 Tailscale IPv4 并开启一次连接。"
  exit 1
fi
name=$(tailscale file cp --targets | awk -v ip="$phone" '$1==ip && !/offline/ { print $2 }')
if [[ -z "$name" ]]; then
  echo "目标手机未上线或无法接收 Taildrop，请核对两端 Tailscale。"
  exit 1
fi
test -f build/PalmDeck.apk || { echo "请先运行 ./build.sh 构建 APK。"; exit 1; }
read -r -p "将 PalmDeck.apk 发给 $name ($phone)？[y/N] " answer
[[ "$answer" == y || "$answer" == Y ]] || exit 0
tailscale file cp build/PalmDeck.apk "$phone:"
