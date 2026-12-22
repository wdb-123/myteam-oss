#!/bin/bash
# Private, versioned installation. Never overwrite an existing account store.
set -euo pipefail
umask 077
rev=ea113097bd14956975129f0008ecccd221d02218
base="$HOME/Library/Application Support/Myteam/Connectors"
root="$base/sau-${rev:0:8}"
if [[ -f "$root/ready" ]]; then echo "Social Auto Upload 已安装 · $root"; exit 0; fi
py="${PYTHON:-$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/python/bin/python3}"
if [[ ! -x "$py" ]]; then py=$(command -v python3.12 || command -v python3.11 || command -v python3); fi
"$py" -c 'import sys; assert (3,10) <= sys.version_info[:2] <= (3,12), "需要 Python 3.10–3.12"'
mkdir -p "$root"
cd "$root"
if [[ ! -f source/pyproject.toml ]]; then
  curl -fLsS --retry 2 --max-time 120 "https://codeload.github.com/dreammis/social-auto-upload/tar.gz/$rev" -o sau.tgz
  echo 'd1f841c40a8e830885682346ac341e8a8a7a8ac4d0fe118813dd895551cc8d05  sau.tgz' | shasum -a 256 -c -
  mkdir -p source
  tar -xzf sau.tgz --strip-components=1 -C source
fi
cd source
if [[ ! -f conf.py ]]; then
  sed 's/^DEBUG_MODE = True/DEBUG_MODE = False/' conf.example.py >conf.py
fi
"$py" -m venv ../venv
../venv/bin/python -m pip install --disable-pip-version-check --only-binary=:all: -e .
export PLAYWRIGHT_BROWSERS_PATH="$root/browser"
../venv/bin/patchright install chromium
for platform in tencent xiaohongshu; do
  ../venv/bin/sau "$platform" login --help >/dev/null
  ../venv/bin/sau "$platform" check --help >/dev/null
done
../venv/bin/sau tencent upload-video --help | grep -q -- --draft
../venv/bin/python -m pip freeze >../installed.txt
echo "$rev" > ../ready
echo "Social Auto Upload 已安装 · $root"
