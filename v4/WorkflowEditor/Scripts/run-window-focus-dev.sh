#!/bin/zsh

set -euo pipefail

ROOT_DIR="${0:A:h:h}"
SCRATCH_DIR="$ROOT_DIR/.build/window-focus-dev"
DERIVED_DATA="$SCRATCH_DIR/DerivedData"
APP_NAME='Workflow Editor Dev'
BUNDLE_ID='com.zenangst.v4.workflow-editor-dev'

reset=false
restart=false
case "$#:${1:-}:${2:-}" in
  0::) ;;
  1:--reset:) reset=true ;;
  1:--restart:) restart=true ;;
  2:--reset:--restart|2:--restart:--reset)
    reset=true
    restart=true
    ;;
  1:--playground:)
    APP_NAME='Window Focus Dev'
    BUNDLE_ID='com.zenangst.v4.window-focus-dev'
    ;;
  *)
    print -u2 'Usage: dev_ui.sh [--reset] [--restart] or dev_ui.sh --playground'
    exit 2
    ;;
esac
APP_PATH="$SCRATCH_DIR/$APP_NAME.app"
RELOAD_LOG="$SCRATCH_DIR/${BUNDLE_ID##*.}-hot-reload.log"
launch_options=()
if $restart; then
  /usr/bin/xcrun swift - "$BUNDLE_ID" "$APP_PATH" <<'SWIFT'
import AppKit

let bundleID = CommandLine.arguments[1]
let path = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
  $0.bundleURL?.resolvingSymlinksInPath().path == path.path
}
for app in apps where !app.isTerminated {
  _ = app.terminate()
}

let deadline = ContinuousClock.now + .seconds(5)
while apps.contains(where: { !$0.isTerminated }), ContinuousClock.now < deadline {
  RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
if apps.contains(where: { !$0.isTerminated }) {
  FileHandle.standardError.write(Data("Workflow Editor Dev didn’t quit. Close it in this checkout and retry --restart.\n".utf8))
  exit(1)
}
SWIFT
  launch_options=(-n)
elif [[ -n "$(/usr/bin/lsappinfo find "bundleID=$BUNDLE_ID")" ]]; then
  print -u2 "Quit $APP_NAME before relaunching it."
  exit 1
fi

cd "$ROOT_DIR"
xcodebuild -scheme WorkflowEditor -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" EMIT_FRONTEND_COMMAND_LINES=YES \
  COMPILATION_CACHE_ENABLE_CACHING=NO build

# Incremental builds may not compile the view, so use the newest log that did.
BUILD_LOG=''
for log in "$DERIVED_DATA"/Logs/Build/*.xcactivitylog(N.om); do
  if gzip -dc "$log" | tr '\r' '\n' |
    grep -F " -primary-file $ROOT_DIR/Sources/FeatureViews/FeatureViews+WindowFocusFields.swift " |
    grep -F 'SDKs/MacOSX' >/dev/null; then
    BUILD_LOG="$log"
    break
  fi
done
if [[ -z "$BUILD_LOG" ]]; then
  print -u2 "No Debug build log contains FeatureViews+WindowFocusFields.swift. Touch that file and rerun this script."
  exit 1
fi

if [[ "$APP_NAME" == 'Workflow Editor Dev' ]]; then
  FIXTURE="$SCRATCH_DIR/editor-home/.config/keyboardcowboy/v4/workflows.json"
  if [[ ! -e "$FIXTURE" ]] || $reset; then
    mkdir -p "${FIXTURE:h}"
    seed="$(mktemp "${FIXTURE:h}/.seed.XXXXXXXX")"
    trap 'rm -f "$seed"' EXIT
    cp "$ROOT_DIR/../Scripts/Fixtures/EditorDevWorkflows.json" "$seed"
    [[ ! -d "$FIXTURE" ]]
    mv -f "$seed" "$FIXTURE"
  fi
  print -r -- "Disposable workflows: $FIXTURE"
fi

mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
install -m 755 "$DERIVED_DATA/Build/Products/Debug/v4" "$APP_PATH/Contents/MacOS/v4"
ditto "$DERIVED_DATA/Build/Products/Debug/WorkflowEditor_WorkflowEditor.bundle" \
  "$APP_PATH/Contents/Resources/WorkflowEditor_WorkflowEditor.bundle"
cat > "$APP_PATH/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundleExecutable</key>
  <string>v4</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP_PATH"
if command -v yabai >/dev/null &&
  ! yabai -m rule --add "label=${BUNDLE_ID##*.}" "app=^$APP_NAME$" manage=off; then
  print -u2 "Could not register the yabai rule; launching $APP_NAME anyway."
fi
# Loopback port 0 refuses the connection so InjectionNext uses its bundled watcher.
: > "$RELOAD_LOG"
open "${launch_options[@]}" --stdout "$RELOAD_LOG" --env NSUnbufferedIO=YES \
  --env INJECTION_HOST=127.0.0.1:0 --env "INJECTION_DIRECTORIES=$ROOT_DIR" \
  "$APP_PATH" --args -HotReloadingBuildLogsDir "$BUILD_LOG"

for attempt in {1..50}; do
  if grep -Fq 'Watching for source changes under' "$RELOAD_LOG"; then
    # InjectionNext can drop the first change while restarting its FSEvents stream.
    print -r -- "$$" > "$SCRATCH_DIR/watcher-prime"
    sleep 0.5
    print -r -- "Hot reload ready. Log: $RELOAD_LOG"
    exit 0
  fi
  sleep 0.2
done
print -u2 "Hot reload watcher did not report readiness. Log: $RELOAD_LOG"
