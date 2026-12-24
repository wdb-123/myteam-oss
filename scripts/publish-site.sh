#!/usr/bin/env bash
# 把已发布的 Myteam.app 打成安装包放进官网，并更新官网的下载信息。
# 用法：bash scripts/publish-site.sh [Myteam.app 路径]   默认 dist/Myteam.app
# build-app.sh release 成功后会自动调用；只读取应用包，不修改它。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
app=${1:-"$root/dist/Myteam.app"}
site="$root/website"
downloads="$site/downloads"
keep=${MYTEAM_SITE_KEEP:-3}
video_src=${MYTEAM_SITE_VIDEO:-}

[[ -d "$app/Contents" && -f "$app/Contents/Info.plist" ]] || { echo "找不到应用包：$app" >&2; exit 1; }
[[ -f "$site/index.html" ]] || { echo "找不到官网目录：$site" >&2; exit 1; }
mkdir -p "$downloads"

plist() { python3 -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb")).get(sys.argv[2],""))' "$app/Contents/Info.plist" "$1"; }
version=$(plist CFBundleShortVersionString)
build=$(plist CFBundleVersion)
min_os=$(plist LSMinimumSystemVersion)
[[ -n "$version" && -n "$build" ]] || { echo '读不到版本号或构建号。' >&2; exit 1; }

bin="$app/Contents/MacOS/Myteam"
if command -v lipo >/dev/null; then archs=$(lipo -archs "$bin"); else archs=$(file -b "$bin"); fi
case "$archs" in
  *arm64*x86_64*|*x86_64*arm64*) chip='Apple 芯片和 Intel' ;;
  *x86_64*) chip='Intel 芯片' ;;
  *) chip='Apple 芯片' ;;
esac

stage=$(mktemp -d "${TMPDIR:-/tmp}/myteam-site.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
base="Myteam-$version-$build"

if command -v hdiutil >/dev/null; then
  mkdir "$stage/root"
  ditto "$app" "$stage/root/Myteam.app"
  ln -s /Applications "$stage/root/Applications"
  hdiutil create -quiet -volname "Myteam $version" -srcfolder "$stage/root" -fs HFS+ -format UDZO -ov "$stage/$base.dmg"
  package="$stage/$base.dmg"
elif command -v ditto >/dev/null; then
  ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$base.zip"
  package="$stage/$base.zip"
else
  # 非 macOS 环境（仅用于本地预览测试）
  (cd "$(dirname "$app")" && zip -qry "$stage/$base.zip" "$(basename "$app")")
  package="$stage/$base.zip"
fi

file_name=$(basename "$package")
mv -f "$package" "$downloads/$file_name"
chmod 644 "$downloads/$file_name"
size=$(wc -c < "$downloads/$file_name" | tr -d ' ')
sha=$(shasum -a 256 "$downloads/$file_name" | awk '{print $1}')

# 宣传片有更新时同步到官网
if [[ -f "$video_src" ]] && ! cmp -s "$video_src" "$site/assets/myteam-mac.mp4"; then
  cp "$video_src" "$site/assets/myteam-mac.mp4"
  echo "已同步宣传片：$video_src"
fi

# 更新说明：优先用 website/notes/<版本号>.md（面向用户的写法），没有就取 CHANGELOG.md 里该版本的段落。
notes_src="$root/CHANGELOG.md"
[[ -f "$notes_src" ]] || notes_src="$root/README.md"
[[ -f "$site/notes/$version.md" ]] && notes_src="$site/notes/$version.md"
# 从更新说明生成，生成 release.js（页面用）和 release.json（程序用）
# 开源仓库的 GitHub Release 作为备用下载（CI 发布时上传同一个安装包）；设 MYTEAM_SITE_GITHUB= 可关闭
github_repo=${MYTEAM_SITE_GITHUB-wdb-123/myteam-oss}
python3 - "$notes_src" "$site" "$version" "$build" "$min_os" "$chip" "downloads/$file_name" "$size" "$sha" "$github_repo" <<'PY'
import json, re, sys, datetime
readme, site, version, build, min_os, chip, file, size, sha, repo = sys.argv[1:]
title, notes, level = '', [], None
lines = open(readme, encoding='utf-8').read().splitlines()
if not any(re.match(r'#+\s*Myteam\s+' + re.escape(version), l) for l in lines):
    lines = ['# Myteam ' + version] + lines  # 独立说明文件可以不写版本标题
for line in lines:
    line = line.rstrip('\n')
    h = re.match(r'^(#+)\s*(.*?)\s*$', line)
    if h:
        if level is not None:
            if len(h.group(1)) <= level:
                break  # 下一个版本
            if h.group(2):
                notes.append(h.group(2))  # 版本里的小标题，官网显示为一段
            continue
        m = re.match(r'#+\s*Myteam\s+' + re.escape(version) + r'(?:\s*·\s*(.*))?\s*$', line)
        if m:
            level, title = len(h.group(1)), (m.group(1) or '').strip()
        continue
    if level is not None and line.strip():
        notes.append(line.strip())
info = {
    'version': version, 'build': build, 'date': datetime.date.today().isoformat(),
    'minimumSystem': min_os or '14.0', 'chip': chip,
    'file': file, 'size': int(size), 'sha256': sha,
    'title': title, 'notes': notes,
}
if repo:
    name = file.rsplit('/', 1)[-1]
    info['github'] = f'https://github.com/{repo}/releases/download/v{version}/{name}'
    info['releasePage'] = f'https://github.com/{repo}/releases/tag/v{version}'
text = json.dumps(info, ensure_ascii=False, indent=2)
open(f'{site}/release.json', 'w', encoding='utf-8').write(text + '\n')
open(f'{site}/release.js', 'w', encoding='utf-8').write(
    '// 由 scripts/publish-site.sh 在每次 release 后自动生成，请勿手改。\nwindow.MYTEAM_RELEASE = ' + text + ';\n')
PY

# 只保留最近几个安装包
{ ls -t "$downloads"/Myteam-*.dmg "$downloads"/Myteam-*.zip 2>/dev/null || true; } | tail -n +$((keep + 1)) | while read -r old; do rm -f "$old"; done

echo "官网下载已更新：website/downloads/${file_name}（$((size / 1048576)) MB）"
