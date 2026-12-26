#!/bin/bash
# Run the real activity and compiled resources on Robolectric, without opening a network connection.
set -euo pipefail
cd "$(dirname "$0")"/../..
qa="$PWD/build/qa"
main="$PWD/app/src/main"
[[ -f "$qa/lib/robolectric-4.14.1.jar" ]] || tests/qa/fetch.sh
mkdir -p "$qa"/{classes/com/android/tools,generated,tmp}
.tools/aapt2 compile --dir "$main/res" -o "$qa/resources.zip"
.tools/aapt2 link -I .tools/android.jar --manifest "$main/AndroidManifest.xml" \
  --java "$qa/generated" -o "$qa/resources.apk" "$qa/resources.zip"
cat > "$qa/classes/com/android/tools/test_config.properties" <<PROPERTIES
android_merged_manifest=$main/AndroidManifest.xml
android_merged_resources=$main/res
android_resource_apk=$qa/resources.apk
android_custom_package=dev.palmdeck
PROPERTIES
find app/src/main/java build/qa/generated -name '*.java' > "$qa/sources"
javac --release 11 -encoding UTF-8 -d "$qa/classes" -cp .tools/android.jar @"$qa/sources"
javac --release 11 -encoding UTF-8 -d "$qa/classes" -cp ".tools/android.jar:$qa/classes:$qa/lib/*" tests/qa/{Activity,Pad,Workspace,RemoteSound}Test.java
cd "$qa"
java -Djava.io.tmpdir="$qa/tmp" -Drobolectric.offline=true -Drobolectric.dependency.dir="$qa/lib" \
  -Xmx2g -cp 'classes:lib/*' org.junit.runner.JUnitCore dev.palmdeck.{Activity,Pad,Workspace,RemoteSound}Test
