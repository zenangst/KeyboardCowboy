#!/bin/zsh
set -euo pipefail

script_dir="${0:A:h}"
destination='/Applications/Keyboard Cowboy v4.app'
bundle_id='com.zenangst.keyboardcowboy.v4'

fail() {
  print -ru2 -- "$*"
  exit 1
}

case "$#:${1:-}" in
  0:) launch=0 ;;
  1:--launch) launch=1 ;;
  *) fail "Usage: ${0:t} [--launch]" ;;
esac

identity="${SIGNING_IDENTITY:-$(git -C "$script_dir" config --local --get keyboardcowboy.debugSigningIdentity || true)}"
if [[ -z "$identity" ]]; then
  listing="$(security find-identity -v -p codesigning)" ||
    fail 'Could not list code-signing identities. Check access to your macOS keychain.'
  hashes="$(print -r -- "$listing" | awk '$1 ~ /^[0-9]+\)$/ && length($2) == 40 && $2 ~ /^[[:xdigit:]]+$/ && ($3 == "\"Apple" && $4 == "Development:" || $3 == "\"Developer" && $4 == "ID" && $5 == "Application:") { print $2 }' | sort -u)"
  identities=(${(f)hashes})
  case ${#identities} in
    0) fail 'No valid Apple Development or Developer ID Application identity found. Create one in Xcode → Settings → Accounts → Manage Certificates, or import one with its private key.' ;;
    1) identity="${identities[1]}" ;;
    *) print -ru2 -- "$listing"
       fail 'Multiple signing identities found. Set SIGNING_IDENTITY or keyboardcowboy.debugSigningIdentity to the desired name or hash.' ;;
  esac
fi
[[ "$identity" != - ]] || fail 'Ad hoc signing is not supported. Unset SIGNING_IDENTITY or remove the checkout signing override to auto-detect an identity.'
[[ -w "${destination:h}" ]] || fail "Write access to ${destination:h} is required."

app="$(CONFIGURATION=release SIGNING_IDENTITY="$identity" WINDOW_FOCUS_VALIDATION=0 "$script_dir/build-app.sh")"
stage="$(mktemp -d "${destination:h}/.keyboardcowboy-v4.XXXXXXXX")"
candidate="$stage/${destination:t}"
previous="$stage/previous.app"
installed=0
cleanup() {
  if [[ "$installed" == 0 && -d "$previous" ]]; then
    if [[ -e "$destination" || -L "$destination" ]] || ! mv "$previous" "$destination"; then
      print -ru2 -- "Could not restore the previous installation. It is at: $previous"
      return
    fi
  fi
  rm -rf "$stage"
}
trap cleanup EXIT

ditto "$app" "$candidate"
codesign --verify --deep --strict -R="identifier \"$bundle_id\" and anchor apple generic" "$candidate"

if [[ -e "$destination" || -L "$destination" ]]; then
  [[ -d "$destination" && ! -L "$destination" ]] ||
    fail "Refusing to replace an unexpected item at $destination."
  old_requirement="$(codesign -d -r- "$destination" 2>/dev/null || true)"
  new_requirement="$(codesign -d -r- "$candidate" 2>/dev/null)"
  [[ -n "$old_requirement" && "$old_requirement" == "$new_requirement" ]] ||
    fail "The installed app has a different signing requirement. Use the original identity to retain permissions."

  running_pattern='^/Applications/Keyboard Cowboy v4\.app/Contents/(MacOS/KeyboardCowboy|Helpers/Keyboard Cowboy Editor\.app/Contents/MacOS/v4)( |$)'
  if pgrep -f "$running_pattern" >/dev/null; then
    print -u2 'Quitting the installed v4 Service and Editor…'
    if ! swift - "$destination" <<'SWIFT'
import AppKit

let service = URL(filePath: CommandLine.arguments[1]).standardizedFileURL
let editor = service.appending(path: "Contents/Helpers/Keyboard Cowboy Editor.app")
for app in NSWorkspace.shared.runningApplications {
  guard let url = app.bundleURL?.standardizedFileURL, url.path == service.path || url.path == editor.path else { continue }
  _ = app.terminate()
}
SWIFT
    then
      fail 'Could not request a graceful quit. Quit v4 manually and rerun local-install.sh.'
    fi
    for _ in {1..50}; do
      pgrep -f "$running_pattern" >/dev/null || break
      sleep 0.2
    done
    if pgrep -f "$running_pattern" >/dev/null; then
      fail 'v4 is still running. Resolve any quit prompts and rerun local-install.sh.'
    fi
  fi
  mv "$destination" "$previous"
fi
mv "$candidate" "$destination"
installed=1
if (( launch )); then
  # A terminal pane's context would pin later workflow helpers to the installer's Rex session.
  unset -m 'REX_*' || true
  open "$destination" || fail "Installed $destination, but could not launch it."
fi
print -r -- "$destination"
