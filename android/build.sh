#!/bin/bash
# Build without a Gradle daemon. API 35, JDK 17, Android Build Tools 35.
set -euo pipefail
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:-$HOME/Library/Android/sdk}
tools="$sdk/build-tools/35.0.0"
platform="$sdk/platforms/android-35/android.jar"
export PATH="$JAVA_HOME/bin:$PATH"
out=../.build/android
mkdir -p "$out"
work=$(mktemp -d "$out/assemble.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{res/drawable,assets,classes,dex}
cp -R res/. "$work/res/"
cp ../iPhone/MyteamPhone/Assets.xcassets/AppIcon.appiconset/AppIcon.png "$work/res/drawable/icon.png"
cp ../iPhone/MyteamPhone/Assets.xcassets/Brand.imageset/Brand.png "$work/assets/icon.png"
java -Djava.awt.headless=true tools/Portraits.java ../Sources/MyteamApp/Resources > "$work/assets/portraits.js"
cp ../iPhone/MyteamPhone/Transcript.{js,html} ../website/remote-{math,markdown}.js assets/* "$work/assets/"
cp ../LICENSE* "$work/assets/"
if [[ "${MYTEAM_OFFLINE_MT:-1}" == 1 ]];then
  if [[ "${MYTEAM_MT_REUSE:-0}" != 1 ]];then bash mt/build.sh; fi
  bash mt/snapdragon.sh
  mkdir -p "$work/dex/lib/arm64-v8a" "$work/assets/mt"
  cp ../.build/mt/{pdf/lib/libpdfium.so,out/libpapermt.so} "$work/dex/lib/arm64-v8a/"
  snap=../.build/mt/llama-b13793/lib
  cp ../.build/mt/libhyjni.so "$snap"/lib{llama,ggml,ggml-base,ggml-cpu,ggml-hexagon,ggml-opencl,ggml-rpc,adreno-opencl-kernels,ggml-htp-v75}.so "$work/dex/lib/arm64-v8a/"
  cp "$snap/LICENSE-adreno-opencl-kernels.txt" "$work/assets/mt/"
  cp ../.build/mt/src/LICENSE "$work/assets/mt/llama.txt"
  cp ../.build/mt/pdf/LICENSE "$work/assets/mt/pdfium.txt"
  cp -R ../.build/mt/pdf/licenses "$work/assets/mt/"
fi
cp "${ZXING_LICENSE:-/dev/null}" "$work/assets/ZXing-LICENSE.txt"
if [[ ! -s "$work/assets/ZXing-LICENSE.txt" ]]; then
  curl -fsSL https://www.apache.org/licenses/LICENSE-2.0.txt -o "$work/assets/ZXing-LICENSE.txt"
fi
zxing=${ZXING_JAR:-"$out/zxing-3.5.3.jar"}
if [[ ! -f "$zxing" ]]; then
  curl -fsSL https://repo.maven.apache.org/maven2/com/google/zxing/core/3.5.3/core-3.5.3.jar -o "$zxing"
fi
echo "8d8064c1636fdaef7189dd9055c7d59950a8940a12f2293956446ec3c109fd82  $zxing" | shasum -a 256 -c -
"$tools/aapt2" compile --dir "$work/res" -o "$work/res.zip"
"$tools/aapt2" link -I "$platform" --manifest AndroidManifest.xml -A "$work/assets" -o "$work/base.apk" "$work/res.zip"
javac -encoding UTF-8 -source 8 -target 8 -bootclasspath "$platform:$tools/core-lambda-stubs.jar" -classpath "$zxing" -d "$work/classes" src/*.java
jar cf "$work/app.jar" -C "$work/classes" .
"$tools/d8" --min-api 28 --lib "$platform" --output "$work/dex" "$work/app.jar" "$zxing"
(cd "$work/dex" && zip -q ../base.apk classes*.dex && if [[ -d lib ]];then zip -qr ../base.apk lib;fi)
"$tools/zipalign" -f 4 "$work/base.apk" "$work/aligned.apk"
# Use the same developer key for local upgrades. Never check the key into source control.
key="${MYTEAM_ANDROID_KEY:-$HOME/.android/myteam-local.jks}"
if [[ ! -e "$key" && -z "${MYTEAM_ANDROID_KEY:-}" ]]; then
  (umask 077; mkdir -p "$(dirname "$key")"; keytool -genkeypair -keystore "$key" -alias myteam -storepass android -keypass android -dname "CN=Myteam Local Development" -keyalg RSA -keysize 3072 -validity 10000)
fi
export MYTEAM_ANDROID_PASSWORD=${MYTEAM_ANDROID_PASSWORD:-android}
"$tools/apksigner" sign --ks "$key" --ks-pass env:MYTEAM_ANDROID_PASSWORD --v4-signing-enabled false --out "$work/Myteam.apk" "$work/aligned.apk"
"$tools/apksigner" verify "$work/Myteam.apk"
mv "$work/Myteam.apk" "$out/Myteam.apk"
echo "$out/Myteam.apk"
