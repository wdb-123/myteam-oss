# Shared by install-app.sh and retire-apps.sh. Always fail closed on unknown
# bundles, unreadable process lists or a failed open-file check.
verify_myteam() {
  local app=$1
  [[ -d "$app" && ! -L "$app" && -x "$app/Contents/MacOS/Myteam" ]] &&
    [[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == local.myteam.staff ]] &&
    codesign --verify --deep --strict "$app"
}

verify_release() {
  local app=$1 key value
  verify_myteam "$app" || return 1
  for key in CFBundleShortVersionString CFBundleVersion; do
    value=$(plutil -extract "$key" raw "$root/Support/Info.plist") || return 1
    [[ -n "$value" && $(plutil -extract "$key" raw "$app/Contents/Info.plist") == "$value" ]] || return 1
  done
}

bundle_idle() {
  local running open_files code
  running=$(ps -axww -o comm=) || return 1
  [[ -n "$running" && "$running" != *"$1/"* ]] || return 1
  if open_files=$(lsof -t +D "$1" 2>&1); then return 1; else code=$?; fi
  [[ "$code" == 1 && -z "$open_files" ]]
}

# An unanswered macOS privacy prompt can leave tccd holding the executable
# read-only after the app exits. An atomic swap preserves that open inode.
# Only permit this for upgrades, never for cleanup of legacy applications.
bundle_replaceable() {
  bundle_idle "$1" && return 0
  local running fields pid i line
  running=$(ps -axww -o comm=) || return 1
  [[ -n "$running" && "$running" != *"$1/"* ]] || return 1
  # macOS lsof +D may return 1 when only some entries are open. Require
  # an identical, successful lookup of the single executable in that case.
  if fields=$(lsof -Fpcfan +D "$1" 2>&1); then :; else
    [[ $? == 1 && -n "$fields" ]] || return 1
    local executable
    executable=$(lsof -Fpcfan "$1/Contents/MacOS/Myteam" 2>&1) || return 1
    [[ "$fields" == "$executable" ]] || return 1
  fi
  local lines=()
  while IFS= read -r line; do lines+=("$line"); done <<< "$fields"
  [[ ${#lines[@]} -ge 5 && ${lines[0]} =~ ^p[0-9]+$ && ${lines[1]} == ctccd ]] || return 1
  pid=${lines[0]#p}
  [[ $(ps -p "$pid" -o comm=) == /System/Library/PrivateFrameworks/TCC.framework/Support/tccd ]] || return 1
  for ((i=2; i<${#lines[@]}; i+=3)); do
    [[ ${lines[i]} =~ ^f[0-9]+$ && ${lines[i+1]:-} == ar &&
       ${lines[i+2]:-} == "n$1/Contents/MacOS/Myteam" ]] || return 1
  done
}

exchange_bundle() {
# Same-volume atomic exchange. Never leave a missing or half-written app.
swift -module-cache-path "$root/.build/clang-cache" - "$1" "$2" "$3" <<'SWIFT'
import Darwin
let args = CommandLine.arguments
let flags = args[3] == "swap" ? RENAME_SWAP : RENAME_EXCL
if renamex_np(args[1], args[2], UInt32(flags)) != 0 { perror("Myteam"); exit(1) }
SWIFT
}
