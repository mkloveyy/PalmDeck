#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -n ${JAVA_HOME:-} ]]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
mkdir -p build/test build/swift-cache
sed '/^struct HostView:/,$d' mac/App.swift > build/test/Host.swift
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  build/test/Host.swift tests/KeepAwakeTest.swift -o build/test/KeepAwakeTest
build/test/KeepAwakeTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/Desktop.swift mac/Sources.swift tests/CaptureSourceTest.swift -o build/test/CaptureSourceTest
build/test/CaptureSourceTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/SystemSound.swift tests/SystemSoundTest.swift -o build/test/SystemSoundTest
build/test/SystemSoundTest
tests/check-upgrade.sh build/PalmDeck.apk
javac --release 11 -encoding UTF-8 -d build/test \
  app/src/main/java/dev/palmdeck/{Gesture,Link}.java tests/{GestureTest,LinkTest}.java
java -cp build/test dev.palmdeck.GestureTest
java -cp build/test dev.palmdeck.LinkTest
tests/integration/run.sh
tests/qa/run.sh
