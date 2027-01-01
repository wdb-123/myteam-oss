#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
sdk=${ANDROID_HOME:-$HOME/Library/Android/sdk}
platform="$sdk/platforms/android-35/android.jar"
tools="$sdk/build-tools/35.0.0"
export PATH="$JAVA_HOME/bin:$PATH"
d=$(mktemp -d .build/mt/check.XXXXXX)
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/classes"
"$tools/aapt2" link -I "$platform" --manifest android/tests/mt/AndroidManifest.xml -o "$d/base.apk"
javac -encoding UTF-8 -source 8 -target 8 -bootclasspath "$platform:$tools/core-lambda-stubs.jar" -classpath "${ZXING_JAR:-.build/android/zxing-3.5.3.jar}" android/src/*.java -d "$d/classes" android/tests/mt/ReaderProbe.java
(cd "$d/classes"; jar cf ../qa.jar sale/myteam/android/ReaderProbe*.class)
"$tools/d8" --min-api 28 --lib "$platform" --output "$d" "$d/qa.jar"
(cd "$d" && zip -q base.apk classes.dex)
"$tools/zipalign" -f 4 "$d/base.apk" "$d/aligned.apk"
export MYTEAM_ANDROID_PASSWORD=${MYTEAM_ANDROID_PASSWORD:-android}
"$tools/apksigner" sign --ks "${MYTEAM_ANDROID_KEY:-$HOME/.android/myteam-local.jks}" --ks-pass env:MYTEAM_ANDROID_PASSWORD --v4-signing-enabled false --out .build/mt/check.apk "$d/aligned.apk"
