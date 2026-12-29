#!/bin/bash
# 只在本机回环地址测试，不使用 ScreenCaptureKit 或辅助功能。
set -euo pipefail
cd "$(dirname "$0")/../.."
out=build/integration
mkdir -p "$out"
swiftc -swift-version 5 -module-cache-path "$out/cache" mac/Server.swift mac/VideoEncoder.swift mac/MacExchange.swift tests/integration/main.swift -o "$out/server"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
javac --release 11 -encoding UTF-8 -d "$out" app/src/main/java/dev/palmdeck/Link.java tests/integration/Integration.java
cd "$out"
java -Djava.awt.headless=true -cp . dev.palmdeck.Integration "$port"
