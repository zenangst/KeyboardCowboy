#!/bin/zsh

set -euo pipefail

ROOT_DIR="${0:A:h:h}"
PRODUCT_NAME="Keyboard Cowboy"
EXECUTABLE_NAME="v4"
CONFIGURATION="${CONFIGURATION:-debug}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
ENTITLEMENTS_PATH="$ROOT_DIR/Resources/V4.entitlements"
INFO_PLIST_PATH="$ROOT_DIR/Resources/Info.plist"
APP_BUILD_DIR="$ROOT_DIR/.build/app/$CONFIGURATION"
APP_PATH="$APP_BUILD_DIR/$PRODUCT_NAME.app"

mkdir -p "$APP_BUILD_DIR"

swift build --package-path "$ROOT_DIR" --configuration "$CONFIGURATION" --product "$EXECUTABLE_NAME" >&2

BIN_DIR="$(swift build --package-path "$ROOT_DIR" --configuration "$CONFIGURATION" --show-bin-path)"
EXECUTABLE_PATH="$BIN_DIR/$EXECUTABLE_NAME"
RESOURCE_BUNDLE="$BIN_DIR/WorkflowEditor_WorkflowEditor.bundle"

if [[ ! -f "$EXECUTABLE_PATH" ]]; then
  print -u2 "error: built executable not found at $EXECUTABLE_PATH"
  exit 1
fi
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
  print -u2 "error: built resource bundle not found at $RESOURCE_BUNDLE"
  exit 1
fi

rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"

cp "$INFO_PLIST_PATH" "$APP_PATH/Contents/Info.plist"
cp "$EXECUTABLE_PATH" "$APP_PATH/Contents/MacOS/$EXECUTABLE_NAME"
ditto "$RESOURCE_BUNDLE" "$APP_PATH/Contents/Resources/${RESOURCE_BUNDLE:t}"
chmod +x "$APP_PATH/Contents/MacOS/$EXECUTABLE_NAME"

codesign --force --sign "$SIGNING_IDENTITY" --entitlements "$ENTITLEMENTS_PATH" "$APP_PATH"

print "$APP_PATH"
