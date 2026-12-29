#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -n ${JAVA_HOME:-} ]]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
mkdir -p build/test build/swift-cache
sed '/^struct HostView:/,$d' mac/App.swift > build/test/Host.swift
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/PrivacyCurtain.swift build/test/Host.swift tests/KeepAwakeTest.swift -o build/test/KeepAwakeTest
build/test/KeepAwakeTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/{Desktop,Sources,VideoEncoder,EditorHit}.swift tests/CaptureSourceTest.swift -o build/test/CaptureSourceTest
build/test/CaptureSourceTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/{Desktop,Sources,VideoEncoder,EditorHit}.swift tests/DisplayWakeTest.swift -o build/test/DisplayWakeTest
build/test/DisplayWakeTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/{Desktop,Sources,VideoEncoder,EditorHit}.swift tests/EditorHitTest.swift -o build/test/EditorHitTest
build/test/EditorHitTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/VideoEncoder.swift mac/MacDecoder.swift tests/VideoTest.swift -o build/test/VideoTest
build/test/VideoTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/Update.swift tests/UpdateTest.swift -o build/test/UpdateTest
build/test/UpdateTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/SystemSound.swift tests/SystemSoundTest.swift -o build/test/SystemSoundTest
build/test/SystemSoundTest
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
  mac/{MacExchange,ViewerSound}.swift tests/ExchangeTest.swift -o build/test/ExchangeTest
build/test/ExchangeTest
tests/check-upgrade.sh build/PalmDeck.apk
javac --release 11 -encoding UTF-8 -d build/test \
  app/src/main/java/dev/palmdeck/{Gesture,Link,EditorFocus}.java tests/{GestureTest,LinkTest,EditorFocusTest}.java
java -cp build/test dev.palmdeck.GestureTest
java -cp build/test dev.palmdeck.EditorFocusTest
java -cp build/test dev.palmdeck.LinkTest
tests/integration/run.sh
bash tests/integration/mac-viewer.sh
tests/qa/run.sh
