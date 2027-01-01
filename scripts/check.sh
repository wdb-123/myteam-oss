#!/usr/bin/env bash
# Single entry point for Myteam developer checks. No arguments keeps the quick path.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)

checklist() {
  cat <<'LIST'
Myteam 开发自测清单
  bash scripts/check.sh --changed       只跑与本次改动相关的检查（日常功能和局部优化用这个）
  bash scripts/check.sh --quick         功能回归，默认选项
  bash scripts/check.sh --performance   只测经典和简洁界面的切换速度
  bash scripts/check.sh --all           功能回归 + 双布局切换 + 输入、缩放、滚动压力测试
  bash scripts/check.sh --list          只显示清单
  .build/debug/MyteamSmokeTests --list-groups / --group <名称>   单独跑核心用例分组，一次列出全部失败
  后两类性能测试可追加 --database "/路径/team.sqlite3"，只读备份后测试。默认使用合成数据。

- [ ] SSH 开发使用临时目录验证原件隔离、过期版本和跨工具交接，不连接真实设备。
- [ ] Linux 桌面核对同意和拒绝、安装包校验、仅查看和接管权限，使用本地模拟端。
- [ ] 核对本次改动、受影响页面和失败分支，新增页面在 PageBenchmark 补切入和返回。
- [ ] 日常功能和局部优化跑 --changed，按改动文件自动挑选检查。
- [ ] 跨模块重构、输入或导航大改跑 --all；对外发版前跑一次 --all。
- [ ] 员工、秘书、群聊互切，返回保留收件人、草稿和原输入框，离开后禁止隐藏输入。
- [ ] 两种布局重复中位数 ≤ 150 ms，单次切换和后续主线程延误均 ≤ 250 ms。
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
  --changed) [[ $# -le 1 ]] || { checklist >&2; exit 2; } ;;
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
  [[ ${skip_linux:-0} == 1 ]] || python3 -I Tests/Scripts/CheckLinuxDesktop.py || exit 1
  swift build || exit 1
  python3 -I scripts/cage-memory/check.py || exit 1
  logs=$(mktemp -d) || exit 1
  # Scope fixture ledgers to this run. Preserve failure reports, not the test state.
  export MYTEAM_PROMPT_LEDGER="$logs/prompts"
  trap 'rm -rf "$logs/prompts"' EXIT
  # smoke_groups: unset or "all" runs every group, "none" skips, otherwise space-separated group names.
  local_groups=()
  case "${smoke_groups:-all}" in
    all) ;;
    none) echo 'PASS: 未改动核心用例覆盖的代码，跳过 MyteamSmokeTests' >"$logs/smoke" ;;
    *) for g in $smoke_groups; do local_groups+=(--group "$g"); done ;;
  esac
  smoke=
  if [[ ${smoke_groups:-all} != none ]]; then
    .build/debug/MyteamSmokeTests ${local_groups[@]+"${local_groups[@]}"} >"$logs/smoke" 2>&1 & smoke=$!
  fi
  .build/debug/Myteam --verify-workbench >"$logs/workbench" 2>&1 & bench=$!
  failed=0
  if [[ -n $smoke ]]; then wait "$smoke" || failed=1; fi
  wait "$bench" || failed=1
  # Every failed expectation is listed in one run; show them before the last lines.
  sed -n '/^== failures/,$p' "$logs/smoke" >&2
  tail -n 1 "$logs/smoke" "$logs/workbench"
  if (( failed )); then echo "功能检查失败，详见 $logs" >&2; exit 1; fi
  rm -f "$logs/smoke" "$logs/workbench"
  rm -rf "$logs/prompts"
  rmdir "$logs"
)

# Map changed files (one per line) to MyteamSmokeTests groups (see `MyteamSmokeTests --list-groups`).
# Prints "all" whenever a file is not clearly covered, "none" when no file reaches the smoke tests.
smoke_groups_for() {
  local file picked=" " add unknown=0
  while IFS= read -r file; do
    [[ -n $file ]] || continue
    add=
    case "$file" in
      Sources/MyteamApp/Resources/Capabilities/*|Sources/MyteamApp/Resources/role*) add="routing skills scenario" ;;
      # The smoke tests do not link the app; --verify-workbench and the perf gate cover it.
      Sources/MyteamApp/*|Sources/MyteamMemory/*) add=- ;;
      Sources/MyteamCore/RemoteDesktop*|Sources/MyteamCore/Desktop*|Sources/MyteamCore/Device*|Sources/MyteamCore/Vault*|Sources/MyteamCore/TaskPreflight*|\
      Sources/MyteamCore/ChannelVault*|Sources/MyteamCore/Persistence/TeamDatabase+Vault*|Sources/MyteamDevices/*|Sources/MyteamDesktop*/*|\
      Sources/MyteamCore/Desktop/*|Sources/MyteamCore/RemoteDesktop/*) add="desktop" ;;
      Sources/MyteamCore/Persistence/*|Sources/MyteamSQLite/*|Sources/MyteamCore/ProjectWriteLock*) add="persistence workspace memory scenario" ;;
      Sources/MyteamCore/Workspace*|Sources/MyteamCore/Workspace/*|Sources/MyteamCore/TeamSwitch*|Sources/MyteamCore/Transfer*|\
      Sources/MyteamCore/Squad*|Sources/MyteamCore/Delegation*|Sources/MyteamCore/Handoff*|Sources/MyteamCore/ParallelWork*|\
      Sources/MyteamCore/Archive*) add="workspace routing scenario persistence" ;;
      Sources/MyteamCore/Routing/*|Sources/MyteamCore/Secretary*|Sources/MyteamCore/SmallTalk*|Sources/MyteamCore/TeamSearch*) add="routing scenario" ;;
      Sources/MyteamStudio/Publishing/DistributionAPI*|Sources/MyteamStudio/Video/RoughCut*) add="distribution" ;;
      Sources/MyteamCore/AccountService*|Sources/MyteamCore/PlanQuota*|Sources/MyteamCore/CursorQuota*|Sources/MyteamCore/Usage*|\
      Sources/MyteamCore/CageRuntime*|Sources/MyteamStudio/Accounts/*) add="accounts" ;;
      Sources/MyteamStudio/*) add="modules distribution" ;;
      Sources/MyteamRadar/*) add="scenario" ;;
      Sources/MyteamPlugins/*|Tests/MyteamCoreTests/PluginChecks.swift|examples/plugins/*) add="plugins" ;;
      Sources/MyteamResearch/*|Sources/MyteamCore/Paper*|Tests/MyteamCoreTests/ResearchChecks.swift) add="research" ;;
      Sources/MyteamCore/Skill*|Sources/MyteamCore/ProjectSkills*|Sources/MyteamCore/Capability*|Sources/MyteamSkills/*) add="skills scenario" ;;
      Sources/MyteamCore/Routine*|Sources/MyteamCore/ScheduleResults*|Sources/MyteamCore/DailyAgenda*|Sources/MyteamCore/ReportSeries*|\
      Sources/MyteamRoutines/*) add="schedule" ;;
      Sources/MyteamCore/SessionCatalog*|Sources/MyteamCore/TeamResource*|Sources/MyteamCore/ConversationDiscovery*|\
      Sources/MyteamCore/MemberRecall*|Sources/MyteamCore/ProjectMemory*|Sources/MyteamCore/Memory*|Sources/MyteamCore/ToolHistory*) add="memory scenario" ;;
      Sources/MyteamCore/AgentClient*|Sources/MyteamCore/AgentAdapter*|Sources/MyteamCore/CodexHistory*|Sources/MyteamCore/CodexDelta*|\
      Sources/MyteamCore/RoleRunner*|Sources/MyteamCore/ProcessTree*|Sources/MyteamCore/PromptLedger*) add="agents scenario" ;;
      Sources/MyteamNavigation/*|Sources/MyteamChat/*|Sources/MyteamEmployees/*|Sources/MyteamExecution/*|Sources/MyteamProjects/*|\
      Sources/MyteamOperations/*|Sources/MyteamFixtures/*|Sources/MyteamConversations/*|Sources/MyteamSettings/*) add="modules" ;;
      Sources/MyteamMigration/*) add="modules scenario" ;;
      Tests/MyteamCoreTests/DesktopChecks.swift|Tests/MyteamCoreTests/VaultChecks.swift|Tests/MyteamCoreTests/SSHChecks.swift|Tests/MyteamCoreTests/PreflightChecks.swift) add="desktop" ;;
      Sources/MyteamCore/ProjectSSH.swift|Sources/MyteamCore/RemoteDevelopment.swift|scripts/cage-memory/*.py) add="desktop agents memory" ;;
      Tests/MyteamCoreTests/WriteLockChecks.swift|Tests/MyteamCoreTests/LayerChecks.swift) add="persistence modules" ;;
      Tests/MyteamCoreTests/TeamChecks.swift|Tests/MyteamCoreTests/TeamSwitchChecks.swift|Tests/MyteamCoreTests/TransferChecks.swift|\
      Tests/MyteamCoreTests/StopChecks.swift|Tests/MyteamCoreTests/ParallelChecks.swift) add="workspace" ;;
      Tests/MyteamCoreTests/RouteChecks.swift) add="routing" ;;
      Tests/MyteamCoreTests/SessionChecks.swift|Tests/MyteamCoreTests/ResourceChecks.swift|Tests/MyteamCoreTests/MemberRecallChecks.swift) add="memory" ;;
      Tests/MyteamCoreTests/ConversationReferenceChecks.swift|Tests/MyteamCoreTests/StrategyChecks.swift) add="memory scenario" ;;
      Tests/MyteamCoreTests/DistributionChecks.swift) add="distribution" ;;
      Tests/MyteamCoreTests/AccountChecks.swift|Tests/MyteamCoreTests/PlanQuotaChecks.swift) add="accounts" ;;
      Tests/MyteamCoreTests/SkillChecks.swift) add="skills" ;;
      Tests/MyteamCoreTests/RoutineChecks.swift|Tests/MyteamCoreTests/ScheduleChecks.swift|Tests/MyteamCoreTests/SecretaryCalendarChecks.swift) add="schedule" ;;
      Tests/MyteamCoreTests/FeatureChecks.swift|Tests/MyteamCoreTests/WorkflowModuleChecks.swift|Tests/MyteamCoreTests/ServiceModuleChecks.swift|\
      Tests/MyteamCoreTests/StudioModuleChecks.swift|Tests/MyteamCoreTests/DictationChecks.swift) add="modules" ;;
      Tests/MyteamCoreTests/AgentChecks.swift) add="agents" ;;
      Tests/MyteamCoreTests/ScenarioChecks.swift|Tests/MyteamCoreTests/RadarChecks.swift|Tests/MyteamCoreTests/LessonChecks.swift|\
      Tests/MyteamCoreTests/PromptChecks.swift|Tests/MyteamCoreTests/SkillReviewChecks.swift|Tests/MyteamCoreTests/ProjectSkillChecks.swift|\
      Tests/MyteamCoreTests/ProductDiscoveryChecks.swift|Tests/MyteamCoreTests/LocalProjectChecks.swift) add="scenario" ;;
      # Command-line probes outside the default run, and the scripts that are not code.
      Tests/MyteamCoreTests/CommandPaletteChecks.swift|Tests/MyteamCoreTests/MemberSpeechChecks.swift|Tests/Scripts/*|\
      Support/*|scripts/*) add=- ;;
      *.swift|Package.swift) unknown=1 ;;
      *) add=- ;;
    esac
    [[ -z $add || $add == - ]] && continue
    for g in $add; do [[ $picked == *" $g "* ]] || picked+="$g "; done
  done <<<"$1"
  if (( unknown )); then echo all
  elif [[ $picked == " " ]]; then echo none
  else echo "${picked# }" | sed 's/ $//'
  fi
}

# --changed: pick checks from the files this branch and working tree touch, compared with origin/main.
if [[ "$mode" == --changed ]]; then
  cd "$root"
  base=$(git merge-base HEAD "${1:-origin/main}" 2>/dev/null || git rev-parse HEAD)
  files=$( { git diff --name-only "$base"; git ls-files --others --exclude-standard; } | sort -u)
  has() { grep -Eq "$1" <<<"$files"; }
  ran=0
  if has '^website/server/'; then
    (cd website/server && node --test) || { echo '官网服务端测试失败' >&2; exit 1; }
    echo '[x] 官网服务端'; ran=1
  fi
  if has '^(Sources/|Tests/|Package\.swift|Support/|scripts/cage-memory/.*\.py$|scripts/(check|build-app|check-performance)\.sh)'; then
    has '(Linux|linux)' || skip_linux=1
    smoke_groups=$(smoke_groups_for "$files")
    echo "核心用例分组：${smoke_groups}"
    quick
    echo "[x] 编译、核心用例（${smoke_groups}）和工作台"; ran=1
    # Navigation timing only when code on the page-switching path changed.
    if has '^Sources/MyteamApp/(Presentation/(Chat/|Shell/|Studio/|[^/]+$)|Application/|Navigation/|Diagnostics/(Page|Rail|ChatMedia)|MyteamApp\.swift)|^Sources/MyteamCore/(Store|Database|Message)|^Package\.swift'; then
      bash "$root/scripts/check-performance.sh"; echo '[x] 双布局切换性能'
    else
      echo '[-] 未改动聊天和页面切换相关代码，跳过性能测试'
    fi
  fi
  (( ran )) || echo '[-] 只改了文档或其他非代码文件，无需运行检查'
  echo "ALL PASSED (--changed，相对 ${1:-origin/main})"
  exit 0
fi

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
