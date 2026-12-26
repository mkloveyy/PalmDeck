#!/bin/bash
set -eu
cd "$(dirname "$0")"/../..
qa="$PWD/build/qa"
mkdir -p "$qa"
export GRADLE_USER_HOME="$qa/gradle-user"
if [[ "${HTTPS_PROXY:-}" == http://127.0.0.1:* ]]; then
    export GRADLE_OPTS="-Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=${HTTPS_PROXY##*:}"
fi
gradle -p tests/qa --no-daemon --project-cache-dir "$qa/gradle" dependenciesForQa
for aar in "$qa"/lib/*.aar; do
    unzip -p "$aar" classes.jar > "${aar%.aar}.jar"
done
