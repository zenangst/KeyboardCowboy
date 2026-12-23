#!/bin/zsh
# Package only. Never install, register, or start either process.
# Default: Debug Editor only. Use --release for both Release bundles.
set -euo pipefail
umask 077
case "${1:-}" in
  '') configuration=debug ;;
  --release) configuration=release ;;
  *) print -u2 "Usage: $0 [--release]"; exit 2 ;;
esac
(( $# <= 1 )) || exit 2
cd "${0:A:h:h}"
mkdir -p .build/private
output=$(mktemp -d "$PWD/.build/private/acceptance.XXXXXXXX")

package() {
  local project=$1 product=$2 name="Keyboard Cowboy Private $3" identifier="com.zenangst.v4.private-${3:l}"
  local app="$output/$name.app" plist="$output/$name.app/Contents/Info.plist" bin
  local -a options=(--package-path "$project" --scratch-path "$PWD/.build/private/$project"
    -c "$configuration" -Xswiftc -DPRIVATE_ACCEPTANCE)
  swift build "${options[@]}" --product "$product" >&2
  bin=$(swift build "${options[@]}" --show-bin-path)
  # Reject a stale production executable before assigning a private identity.
  LC_ALL=C grep -aFq "$identifier" "$bin/$product" || return 1
  mkdir -p "$app/Contents/MacOS"
  cp "$bin/$product" "$app/Contents/MacOS/"
  plutil -create xml1 "$plist"
  plutil -insert CFBundleExecutable -string "$product" "$plist"
  plutil -insert CFBundleIdentifier -string "$identifier" "$plist"
  plutil -insert CFBundleName -string "$name" "$plist"
  plutil -insert CFBundleDisplayName -string "$name" "$plist"
  plutil -insert CFBundlePackageType -string APPL "$plist"
  plutil -insert CFBundleVersion -string 1 "$plist"
  plutil -insert CFBundleShortVersionString -string 0.1 "$plist"
  plutil -insert LSMinimumSystemVersion -string 14.0 "$plist"
  if [[ $project == WorkflowEditor ]]; then
    mkdir "$app/Contents/Resources"
    ditto "$bin/WorkflowEditor_WorkflowEditor.bundle" "$app/Contents/Resources/WorkflowEditor_WorkflowEditor.bundle"
  else
    plutil -insert LSUIElement -bool YES "$plist"
  fi
  codesign --force --sign - "$app"
  codesign --verify --deep --strict -R="identifier \"$identifier\"" "$app"
  [[ $(plutil -extract CFBundleIdentifier raw "$plist") == "$identifier" ]]
}

if [[ $configuration == debug ]]; then
  package WorkflowEditor v4 Editor
else
  package WorkflowEditor v4 Editor &
  editor=$!
  package Service KeyboardCowboy Service &
  service=$!
  result=0
  wait "$editor" || result=1
  wait "$service" || result=1
  (( result == 0 )) || exit 1
fi
print -r -- "$output"
