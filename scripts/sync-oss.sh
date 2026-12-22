#!/usr/bin/env bash
# 把私有仓库已提交的代码（HEAD）同步到开源仓库，可选同时打版本 tag 触发发布。
#
#   bash scripts/sync-oss.sh --dry-run   只生成并扫描，不提交不推送
#   bash scripts/sync-oss.sh             同步到开源仓库 main
#   bash scripts/sync-oss.sh --release   同步，并给两个仓库打 v<版本号> tag、推送
#                                       开源仓库收到 tag 后由 GitHub Actions 构建、发 Release、更新官网
#
# 只发布 HEAD，未提交的改动不会出去。排除清单见 scripts/oss-exclude.txt。
# 推送前扫描密钥、私钥、本机路径和私人邮箱，命中就停止。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
repo=${MYTEAM_OSS_REPO:-wdb-123/myteam-oss}
author_name=${MYTEAM_OSS_NAME:-wdb-123}
author_email=${MYTEAM_OSS_EMAIL:-63610758+wdb-123@users.noreply.github.com}
mode=sync
case "${1:-}" in
  '') ;;
  --dry-run) mode=dry ;;
  --release) mode=release ;;
  *) echo '用法：bash scripts/sync-oss.sh [--dry-run|--release]' >&2; exit 2 ;;
esac

cd "$root"
plist_value() { git show HEAD:Support/Info.plist | python3 -c 'import plistlib,sys; print(plistlib.loads(sys.stdin.buffer.read())[sys.argv[1]])' "$1"; }
version=$(plist_value CFBundleShortVersionString)
build=$(plist_value CFBundleVersion)
tag="v$version"
head=$(git rev-parse --short HEAD)
subject=$(git log -1 --format=%s HEAD)

if [[ $mode == release ]]; then
  if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    echo "私有仓库已有 ${tag}。发新版先改 Support/Info.plist 的版本号并提交。" >&2; exit 1
  fi
  if ! git diff --quiet HEAD -- Support/Info.plist; then
    echo 'Support/Info.plist 有未提交的改动，先提交再发布。' >&2; exit 1
  fi
  grep -Eq "^#+ *Myteam $(printf '%s' "$version" | sed 's/\./\\./g')( |$)" CHANGELOG.md ||
    echo "提示：CHANGELOG.md 里没有 Myteam $version 的段落，Release 说明会是空的。" >&2
fi

work="$root/.build/oss"
export_dir="$work/export"
clone="$work/repo"
mkdir -p "$work"
rm -rf "$export_dir"
mkdir -p "$export_dir"
git archive HEAD | tar -x -C "$export_dir"

# 排除不开源的目录（就算以后被误提交也不会带出去）
while IFS= read -r line; do
  line=${line%%#*}; line=$(printf '%s' "$line" | sed 's/[[:space:]]*$//')
  [[ -n "$line" ]] || continue
  rm -rf "$export_dir/${line%/}"
done < "$root/scripts/oss-exclude.txt"

# 扫描：命中即停止。本机路径、主机名和非 noreply 的提交邮箱在运行时取，不写进脚本。
private=$(mktemp)
trap 'rm -f "$private"' EXIT
{
  printf '%s/\n' "$HOME"
  host=$(scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null || true)
  [[ ${#host} -ge 4 ]] && printf '%s\n' "$host"
  git log --format='%ae' | grep -v 'noreply' | sort -u
} | grep -v '^$' > "$private" || true
scan=$( {
  grep -rnIE \
    -e 'sk-ant-[A-Za-z0-9_-]{16,}' -e 'sk-[A-Za-z0-9]{32,}' -e 'gh[pousr]_[A-Za-z0-9]{30,}' -e 'github_pat_[A-Za-z0-9_]{30,}' \
    -e 'AKIA[0-9A-Z]{16}' -e 'xox[bap]-[A-Za-z0-9-]{20,}' -e 'AIza[0-9A-Za-z_-]{35}' -e 're_[A-Za-z0-9]{8}_[A-Za-z0-9]{20,}' \
    -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' "$export_dir"
  [[ -s "$private" ]] && grep -rnIF -f "$private" "$export_dir"
} 2>/dev/null || true)
if [[ -n "$scan" ]]; then
  echo '发现疑似密钥或私人信息，已停止：' >&2
  printf '%s\n' "$scan" | sed "s|$export_dir/||" | cut -c1-160 >&2
  exit 1
fi
files=$(find "$export_dir" -type f | wc -l | tr -d ' ')
echo "开源快照：$files 个文件，来自 ${head}（${subject}），版本 ${version}（${build}）"
[[ $mode == dry ]] && { echo "只做了检查，快照在 $export_dir"; exit 0; }

if [[ ! -d "$clone/.git" ]]; then
  rm -rf "$clone"
  git clone -q "https://github.com/$repo.git" "$clone"
fi
git -C "$clone" fetch -q origin
git -C "$clone" checkout -q main
git -C "$clone" reset -q --hard origin/main
# 防止把开源仓库退回旧版本：构建号只能持平或变大
oss_build=$(python3 -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb"))["CFBundleVersion"])' "$clone/Support/Info.plist" 2>/dev/null || echo 0)
if [[ "$oss_build" =~ ^[0-9]+$ ]] && (( 10#$build < 10#$oss_build )); then
  echo "已提交代码的构建号 $build 比开源仓库的 $oss_build 旧，停止同步。先提交新版本的改动再同步。" >&2
  exit 1
fi
rsync -a --delete --exclude '/.git/' "$export_dir/" "$clone/"
git -C "$clone" add -A
if git -C "$clone" diff --cached --quiet; then
  echo '开源仓库已经是最新代码。'
else
  git -C "$clone" -c user.name="$author_name" -c user.email="$author_email" \
    commit -q -m "Sync Myteam $version ($build): $subject"
  git -C "$clone" push -q origin main
  echo "已推送到 https://github.com/$repo"
fi

if [[ $mode == release ]]; then
  if git -C "$clone" ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null 2>&1; then
    echo "开源仓库已有 ${tag}，没有重复发布。" >&2; exit 1
  fi
  git -C "$clone" -c user.name="$author_name" -c user.email="$author_email" \
    tag -a "$tag" -m "Myteam $version ($build)"
  git -C "$clone" push -q origin "$tag"
  git -c user.name="$author_name" -c user.email="$author_email" tag -a "$tag" -m "Myteam $version ($build)" HEAD
  git push -q origin "$tag" || echo "私有仓库 tag $tag 已建好，但推送失败，稍后执行：git push origin $tag" >&2
  echo "已打 ${tag}。构建和发布进度：https://github.com/$repo/actions"
fi
