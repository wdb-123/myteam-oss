#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=.build/mt
mkdir -p "$d"
sha=2c7e2f93b59af68527ca079a5d59f88f7bce2f5059ddb9759c72fc1d70a6b8a1
if [[ ! -f "$d/snap.tgz" ]]; then
  curl -fLsS --retry 2 https://github.com/ggml-org/llama.cpp/releases/download/b13793/llama-b13793-bin-android-arm64-snapdragon.tar.gz -o "$d/snap.tmp"
  echo "$sha  $d/snap.tmp" | shasum -a 256 -c -
  mv "$d/snap.tmp" "$d/snap.tgz"
fi
echo "$sha  $d/snap.tgz" | shasum -a 256 -c -
tar xzf "$d/snap.tgz" -C "$d"
sdk=$d/llama-b13793
ndk="${ANDROID_NDK_HOME:-${ANDROID_HOME:-$HOME/Library/Android/sdk}/ndk/27.3.13750724}"
cc="${MYTEAM_ARM_CC:-$ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android28-clang}"
"$cc" -std=c11 -O3 -fPIC -shared -Wno-deprecated-declarations -I"$sdk/include" -L"$sdk/lib" \
    -Wl,-z,max-page-size=16384 -Wl,-soname,libhyjni.so -D_GNU_SOURCE android/mt/accelerate.c \
    -lllama -lggml -lggml-base -llog -ldl -o "$d/libhyjni.so"
