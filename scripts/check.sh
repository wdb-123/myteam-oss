#!/usr/bin/env bash
# Single entry point for Myteam developer checks. No arguments keeps the quick path.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)

checklist() {
  cat <<'LIST'
Myteam 开发自测清单
  bash scripts/check.sh --quick         功能回归，默认选项
  bash scripts/check.sh --performance   只测经典和简洁界面的切换速度
  bash scripts/check.sh --all           功能回归 + 双布局切换 + 输入、缩放、滚动压力测试
  bash scripts/check.sh --list          只显示清单
  后两类性能测试可追加 --database "/路径/team.sqlite3"，只读备份后测试。默认使用合成数据。

- [ ] 核对本次改动、受影响页面和失败分支，新增页面在 PageBenchmark 补切入和返回。
- [ ] 代码改动跑 --quick，确认模块依赖、核心用例和工作台回归均通过。
- [ ] 界面、输入、导航变更和发布验收跑 --all，已包含 --quick。
- [ ] 员工、秘书、群聊互切，返回保留收件人、草稿和原输入框，离开后禁止隐藏输入。
- [ ] 两种布局重复中位数 ≤ 100 ms，单次切换和后续主线程延误均 ≤ 250 ms。
- [ ] 压测打开后单步 CPU 用时 ≤ 250 ms，首次打开单列。
- [ ] 人工核对受影响的交互，例如长文展开收起、图片预览、附件移除、中文输入。
- [ ] 交付注明命令、版本、数据来源、最慢项、失败与未测项，人工项单独确认。
- [ ] 发布前跑 bash Tests/Scripts/CheckRelease.sh，确认所有功能共用 dist/Myteam.app，调试包不进入 dist。
LIST
}

mode=${1:---quick}
if (( $# )); then shift; fi
case "$mode" in
  --list|--help|-h) [[ $# == 0 ]] || exit 2; checklist; exit 0 ;;
  --quick) [[ $# == 0 ]] || { checklist >&2; exit 2; } ;;
  --performance|--all)
    if (( $# )) && ! [[ $# == 2 && $1 == --database && -f $2 ]]; then
      checklist >&2
      exit 2
    fi ;;
  *) checklist >&2; exit 2 ;;
esac

quick() (
  cd "$root"
  bash Tests/Scripts/CheckArchitecture.sh
  swift build || exit 1
  logs=$(mktemp -d) || exit 1
  .build/debug/MyteamSmokeTests >"$logs/smoke" 2>&1 & smoke=$!
  .build/debug/Myteam --verify-workbench >"$logs/workbench" 2>&1 & bench=$!
  failed=0
  wait "$smoke" || failed=1
  wait "$bench" || failed=1
  tail -n 1 "$logs/smoke" "$logs/workbench"
  if (( failed )); then echo "功能检查失败，详见 $logs" >&2; exit 1; fi
  rm -f "$logs/smoke" "$logs/workbench"
  rmdir "$logs"
)

if [[ "$mode" != --performance ]]; then
  quick
  echo '[x] 核心用例和工作台'
fi
if [[ "$mode" == --all ]]; then
  bash "$root/scripts/check-performance.sh" --stress "$@"
elif [[ "$mode" == --performance ]]; then
  bash "$root/scripts/check-performance.sh" "$@"
fi
echo "ALL PASSED (${mode}，仅所选自动检查)"
