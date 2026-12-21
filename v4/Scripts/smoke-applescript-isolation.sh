#!/bin/zsh
set -euo pipefail

root="${0:A:h:h}"
case "${1:-}" in
  '') automation=0 ;;
  --automation) automation=1 ;;
  --identity) automation=2 ;;
  *) echo 'Usage: smoke-applescript-isolation.sh [--automation|--identity]' >&2; exit 1 ;;
esac
: "${SIGNING_IDENTITY:?Set a Developer ID Application signing identity}"
: "${TEAM_ID:?Set the signing team ID}"
[[ "$TEAM_ID" =~ '^[A-Z0-9]{10}$' ]] || exit 1
scratch="$(mktemp -d "${TMPDIR:-/tmp}/kc-script-probe.XXXXXXXX")"
scratch="${scratch:A}"
trap 'rm -rf "$scratch"' EXIT
host="$scratch/KC Isolation Probe.app"
identifier=com.zenangst.keyboardcowboy.isolationprobe
helper="$host/Contents/XPCServices/Arithmetic.xpc"

bundle() {
  local plist="$1/Contents/Info.plist"
  mkdir -p "$1/Contents/MacOS"
  plutil -create xml1 "$plist"
  plutil -insert CFBundleIdentifier -string "$2" "$plist"
  plutil -insert CFBundlePackageType -string "$3" "$plist"
  plutil -insert CFBundleExecutable -string Probe "$plist"
  plutil -insert CFBundleVersion -string 1 "$plist"
  plutil -insert ProbeTeam -string "$TEAM_ID" "$plist"
  if (( automation )); then
    plutil -insert CFBundleName -string 'KC Isolation Probe' "$plist"
    if (( automation == 1 )); then
      plutil -insert NSAppleEventsUsageDescription -string 'Compare read-only version requests from the probe and its embedded helper.' "$plist"
    fi
  fi
}

bundle "$host" "$identifier" APPL
mkdir -p "$host/Contents/Resources"
print -rn -- 'fixture' > "$host/Contents/Resources/Counter.txt"
bundle "$helper" "$identifier.arithmetic" 'XPC!'
plutil -insert XPCService -json '{"ServiceType":"Application","RunLoopType":"NSRunLoop"}' "$helper/Contents/Info.plist"
build=(--package-path "$root/Features/Scripting" -c release)
swift build "${build[@]}" --product ScriptingFeature
bin="$(swift build "${build[@]}" --show-bin-path)"
mach=(--package-path "$root/Components/MachPortSystem" -c release)
swift build "${mach[@]}" --product MachPortSystem
events="$(swift build "${mach[@]}" --show-bin-path)"
flags=(-swift-version 6 -parse-as-library -O -I "$bin" "$root/Scripts/AppleScriptIsolationProbe.swift"
       "$bin/libScriptingFeature.a")
sign=(codesign --force --options runtime --timestamp=none --sign "$SIGNING_IDENTITY")
if (( automation )); then
  flags+=(-D AUTOMATION_PROBE "$root/Scripts/AppleScriptIsolationProbe+Automation.swift")
fi
if (( automation == 2 )); then
  flags+=(-D IDENTITY_ONLY)
elif (( automation == 1 )); then
  plutil -create xml1 "$scratch/automation.plist"
  plutil -insert 'com\.apple\.security\.automation\.apple-events' -bool true "$scratch/automation.plist"
  sign+=(--entitlements "$scratch/automation.plist")
fi
swiftc "${flags[@]}" -D PROBE_HELPER -o "$helper/Contents/MacOS/Probe"
if (( !automation )); then
  executor="$host/Contents/XPCServices/AppleScriptExecutor.xpc"
  bundle "$executor" "$identifier.AppleScriptExecutor" 'XPC!'
  plist="$executor/Contents/Info.plist"
  plutil -insert SigningTeam -string "$TEAM_ID" "$plist"
  plutil -insert XPCService -json '{"ServiceType":"Application","RunLoopType":"NSRunLoop"}' "$plist"
  swift build "${build[@]}" --product AppleScriptExecutor
  cp "$bin/AppleScriptExecutor" "$executor/Contents/MacOS/Probe"
  "${sign[@]}" "$executor"
fi
swiftc "${flags[@]}" -I "$events" "$events/libMachPortSystem.a" \
  "$root/Scripts/AppleScriptIsolationProbe+Latency.swift" -o "$host/Contents/MacOS/Probe"
"${sign[@]}" "$helper"
"${sign[@]}" "$host"
requirement="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM_ID\""
codesign --verify --strict -R="$requirement" "$helper"
codesign --verify --deep --strict -R="$requirement" "$host"
echo 'Signed host and embedded XPC service verified'
if (( automation )); then
  # LaunchServices makes the disposable app, not the terminal, the requesting host.
  open -n -g -W --stdout "$scratch/result" --stderr "$scratch/errors" "$host"
  cat "$scratch/result"
  grep -qx 'Automation comparison complete' "$scratch/result"
  exit
fi
"$host/Contents/MacOS/Probe"

# Same signing team and helper, but not the designated host identifier.
denied="$scratch/Other.app"
ditto "$host" "$denied"
plutil -replace CFBundleIdentifier -string "$identifier.other" "$denied/Contents/Info.plist"
"${sign[@]}" "$denied"
codesign --verify --deep --strict -R="$requirement" "$denied"
"$denied/Contents/MacOS/Probe" --expect-rejection
