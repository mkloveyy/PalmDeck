#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=build/test/viewer
mkdir -p "$out"
# Share the integration fakes. Never touch the user's desktop or login keychain.
sed '/^let suite =/,$d' tests/integration/main.swift > "$out/Fakes.swift"
cat >> "$out/Fakes.swift" <<'SWIFT'
func finish(_ s:String) -> Never { fatalError(s) }
let server = Server(defaults:UserDefaults(suiteName:"dev.palmdeck.tests.fake")!)
SWIFT
testSource=MacViewer
if [[ ${1:-} == --orientation ]]; then testSource=ViewerOrientation; fi
swiftc -parse-as-library -swift-version 5 -module-cache-path build/swift-cache \
    mac/{Server,VideoEncoder,ViewerLink,MacDecoder,RemoteCanvas,MacExchange,ViewerSound}.swift "$out/Fakes.swift" "tests/integration/$testSource.swift" -o "$out/$testSource"
if [[ $testSource == ViewerOrientation ]]; then exec "$out/$testSource"; fi
ports=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); t=socket.socket(); t.bind(("127.0.0.1",0)); print(s.getsockname()[1], t.getsockname()[1])')
cd build/integration
../test/viewer/MacViewer $ports
