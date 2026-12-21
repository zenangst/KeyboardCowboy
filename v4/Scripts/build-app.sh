#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
SERVICE_DIR="$ROOT_DIR/Service"
CLI_DIR="$ROOT_DIR/CLI"
export CONFIGURATION="${CONFIGURATION:-debug}"
if [[ "$CONFIGURATION" == debug && -z "${SIGNING_IDENTITY:-}" ]]; then
  SIGNING_IDENTITY="$(git -C "$ROOT_DIR" config --local --get keyboardcowboy.debugSigningIdentity || true)"
fi
export SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
build_flags=()
sign_flags=()
app_configuration="$CONFIGURATION"
if [[ "${WINDOW_FOCUS_VALIDATION:-0}" == 1 ]]; then
  if [[ "$CONFIGURATION" != release || "$SIGNING_IDENTITY" == - ]]; then
    print -u2 "Window Focus validation requires CONFIGURATION=release and a Developer ID SIGNING_IDENTITY."
    exit 1
  fi
  build_flags=(-Xswiftc -D -Xswiftc WINDOW_FOCUS_VALIDATION)
  sign_flags=(--options runtime)
  app_configuration=window-focus-validation
fi
APP_PATH="$SERVICE_DIR/.build/app/$app_configuration/Keyboard Cowboy.app"
EDITOR_PATH="$("$ROOT_DIR/WorkflowEditor/Scripts/build-app.sh")"

swift build --package-path "$SERVICE_DIR" --configuration "$CONFIGURATION" --product KeyboardCowboy "${build_flags[@]}" >&2
BIN_DIR="$(swift build --package-path "$SERVICE_DIR" --configuration "$CONFIGURATION" --show-bin-path "${build_flags[@]}")"
swift build --package-path "$CLI_DIR" --configuration "$CONFIGURATION" --product kc >&2
CLI_BIN_DIR="$(swift build --package-path "$CLI_DIR" --configuration "$CONFIGURATION" --show-bin-path)"

rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Helpers"
cp "$SERVICE_DIR/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
cp "$BIN_DIR/KeyboardCowboy" "$APP_PATH/Contents/MacOS/KeyboardCowboy"
cp "$CLI_BIN_DIR/kc" "$APP_PATH/Contents/MacOS/kc"
ditto "$EDITOR_PATH" "$APP_PATH/Contents/Helpers/Keyboard Cowboy Editor.app"
if [[ "${WINDOW_FOCUS_VALIDATION:-0}" == 1 ]]; then
  codesign --force --sign "$SIGNING_IDENTITY" --options runtime --preserve-metadata=entitlements \
    "$APP_PATH/Contents/Helpers/Keyboard Cowboy Editor.app"
fi
codesign --force --sign "$SIGNING_IDENTITY" "${sign_flags[@]}" "$APP_PATH/Contents/MacOS/kc"
if [[ "$SIGNING_IDENTITY" != - ]]; then
  team="$(codesign -dv --verbose=4 "$APP_PATH/Contents/MacOS/kc" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [[ "$team" =~ '^[A-Z0-9]{10}$' ]] || { print -u2 'Missing signing team for AppleScript executor'; exit 1; }
  info="$APP_PATH/Contents/Info.plist"
  plutil -insert SigningTeam -string "$team" "$info"
  identifier="$(plutil -extract CFBundleIdentifier raw "$info").AppleScriptExecutor"
  executor="$APP_PATH/Contents/XPCServices/AppleScriptExecutor.xpc"
  mkdir -p "$executor/Contents/MacOS"
  build=(--package-path "$ROOT_DIR/Features/Scripting" --configuration "$CONFIGURATION")
  swift build "${build[@]}" --product AppleScriptExecutor >&2
  cp "$(swift build "${build[@]}" --show-bin-path)/AppleScriptExecutor" "$executor/Contents/MacOS/"
  plist="$executor/Contents/Info.plist"
  plutil -create xml1 "$plist"
  plutil -insert CFBundleIdentifier -string "$identifier" "$plist"
  plutil -insert CFBundleExecutable -string AppleScriptExecutor "$plist"
  plutil -insert CFBundlePackageType -string 'XPC!' "$plist"
  plutil -insert CFBundleVersion -string "$(plutil -extract CFBundleVersion raw "$info")" "$plist"
  plutil -insert SigningTeam -string "$team" "$plist"
  plutil -insert NSAppleEventsUsageDescription -string "$(plutil -extract NSAppleEventsUsageDescription raw "$info")" "$plist"
  plutil -insert XPCService -json '{"ServiceType":"Application","RunLoopType":"NSRunLoop"}' "$plist"
  codesign --force --sign "$SIGNING_IDENTITY" --options runtime \
    --entitlements "$SERVICE_DIR/Resources/AppleScriptExecutor.entitlements" "$executor"
  codesign --verify --strict -R="anchor apple generic and identifier \"$identifier\" and certificate leaf[subject.OU] = \"$team\"" "$executor"
  sign_flags+=(--entitlements "$SERVICE_DIR/Resources/AppleScriptExecutor.entitlements")
fi
codesign --force --sign "$SIGNING_IDENTITY" "${sign_flags[@]}" "$APP_PATH"
if [[ "${WINDOW_FOCUS_VALIDATION:-0}" == 1 ]]; then
  codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$APP_PATH"
fi

print -r -- "$APP_PATH"
