#!/bin/zsh

set -euo pipefail

ROOT_DIR="${0:A:h:h}"
SCRATCH_DIR="$ROOT_DIR/.build/window-focus-dev"
DERIVED_DATA="$SCRATCH_DIR/DerivedData"
APP_PATH="$SCRATCH_DIR/Window Focus Dev.app"

cd "$ROOT_DIR"
xcodebuild -scheme WorkflowEditor -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" EMIT_FRONTEND_COMMAND_LINES=YES \
  COMPILATION_CACHE_ENABLE_CACHING=NO build

# Incremental builds may not compile the view, so use the newest log that did.
BUILD_LOG=''
for log in "$DERIVED_DATA"/Logs/Build/*.xcactivitylog(N.om); do
  if gzip -dc "$log" | tr '\r' '\n' |
    grep -F " -primary-file $ROOT_DIR/Sources/FeatureViews/WindowFocusFields.swift " |
    grep -F 'SDKs/MacOSX' >/dev/null; then
    BUILD_LOG="$log"
    break
  fi
done
if [[ -z "$BUILD_LOG" ]]; then
  print -u2 "No Debug build log contains WindowFocusFields.swift. Touch that file and rerun this script."
  exit 1
fi

mkdir -p "$APP_PATH/Contents/MacOS"
install -m 755 "$DERIVED_DATA/Build/Products/Debug/v4" "$APP_PATH/Contents/MacOS/v4"
cat > "$APP_PATH/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>com.zenangst.v4.window-focus-dev</string>
  <key>CFBundleName</key>
  <string>Window Focus Dev</string>
  <key>CFBundleExecutable</key>
  <string>v4</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP_PATH"
if command -v yabai >/dev/null &&
  ! yabai -m rule --add label=kc-window-focus-dev app='^Window Focus Dev$' manage=off; then
  print -u2 "Could not register the yabai rule; launching Window Focus Dev anyway."
fi
open --env "INJECTION_DIRECTORIES=$ROOT_DIR" "$APP_PATH" --args -HotReloadingBuildLogsDir "$BUILD_LOG"
