#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
ndk="${ANDROID_NDK_HOME:-${ANDROID_HOME:-$HOME/Library/Android/sdk}/ndk/27.3.13750724}"
mkdir -p .build/mt
cd .build/mt
commit=1e411d8f5a1e23525fa3265dfb4bd76265465397
if [[ ! -d src/.git ]]; then
  git init -q src
  git -C src remote add origin https://github.com/sjl623/llama.cpp.git
  git -C src sparse-checkout init --cone
  git -C src sparse-checkout set include src ggml cmake
  git -C src fetch --filter=blob:none --depth=1 origin "$commit"
  git -C src checkout -q --detach FETCH_HEAD
fi
test "$(git -C src rev-parse HEAD)" = "$commit"
if [[ ! -f pdf.tgz ]];then
  curl -fLsS --retry 2 https://github.com/bblanchon/pdfium-binaries/releases/download/chromium/8230/pdfium-android-arm64.tgz -o pdf.tgz
fi
echo 'ed3c3ea004f2ebba30b1f9f3866a6fdf16895cf2be135a7d276441e10d07cae8  pdf.tgz' | shasum -a 256 -c -
mkdir -p pdf
tar -xzf pdf.tgz -C pdf
# AngelSlim's original 440 MiB GGUF stores STQ1_0 as 42, now taken by Q2_0.
# This private reader accepts only our SHA-256 pinned weight file. Never edit it.
python3 - <<'PY'
from pathlib import Path
p=Path('src/ggml/src/gguf.cpp')
s=p.read_text()
line="ok = ok && gr.read(info.t.type);"
assert s.count(line)==1
if 'MYTEAM_STQ' not in s:
    p.write_text(s.replace(line,line+'\n            if (ok && int(info.t.type) == 42) info.t.type = GGML_TYPE_STQ1_0; // MYTEAM_STQ'))
PY
cmake -S "$root/android/mt" -B out -G Ninja -DDEPS="$PWD" \
  -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" -DANDROID_ABI=arm64-v8a \
  -DANDROID_PLATFORM=android-28 -DANDROID_STL=c++_static -DCMAKE_BUILD_TYPE=Release
cmake --build out --target papermt -j 6
"$ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-strip" out/libpapermt.so
