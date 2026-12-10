#!/bin/bash
# Build only. Never register, launch or grant permissions to either app.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
v4=$(cd "$here/../../.." && pwd)
out=$(mktemp -d "${TMPDIR:-/tmp}/tab-delivery.XXXXXXXX")
echo "Acceptance artifacts: $out" >&2
mkdir -p "$out/v4" "$out/Packages"
rsync -a --exclude=.build --exclude=.swiftpm "$v4"/{Components,Features,Triggers,Service} "$out/v4/"
rsync -a --exclude=.build --exclude=.swiftpm "$v4/../Packages/RingBuffer" "$out/Packages/"
service="$out/v4/Service"
id=local.keyboardcowboy.TabDelivery
/usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $id.Service" "$service/Resources/Info.plist"
cat > "$service/Sources/TabHoldActions.swift" <<'SWIFT'
import Foundation

@MainActor
enum TabHoldActions {
  static func preflight() throws {}
  static func openSpotlight() async throws { FileHandle.standardError.write(Data("SINK D\n".utf8)) }
  static func openRex() async throws { FileHandle.standardError.write(Data("SINK E\n".utf8)) }
}
SWIFT
# Limit eligibility to our own witness; abort the build if the production seam has moved.
python3 - "$service/Sources/ModifierRemapRuntime.swift" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
old = "ModifierRemapRuntime.target(for: NSWorkspace.shared.frontmostApplication)"
if s.count(old) != 1:
    sys.exit("Review frontmost target seam before building")
p.write_text(s.replace(old, """() -> MomentaryLayerInput.Target? in
      let app = NSWorkspace.shared.frontmostApplication
      guard app?.bundleIdentifier == "local.keyboardcowboy.TabDelivery.Witness" else { return nil }
      return ModifierRemapRuntime.target(for: app)"""))
PY
swift build --package-path "$service" --product KeyboardCowboy -c release >&2
bin=$(swift build --package-path "$service" --show-bin-path -c release)
for name in Service Witness; do
  bundle="$out/$name.app/Contents"
  mkdir -p "$bundle/MacOS"
  cp "$service/Resources/Info.plist" "$bundle/Info.plist"
  if [[ $name == Service ]]; then
    cp "$bin/KeyboardCowboy" "$bundle/MacOS/"
  else
    /usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $id.Witness" "$bundle/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set CFBundleExecutable Witness' "$bundle/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set CFBundleName Tab Delivery Witness' "$bundle/Info.plist"
    /usr/libexec/PlistBuddy -c 'Delete LSUIElement' "$bundle/Info.plist"
    xcrun --sdk macosx clang -fobjc-arc -framework Cocoa "$here/Witness.m" -o "$bundle/MacOS/Witness"
  fi
  codesign --sign "${SIGNING_IDENTITY:--}" "$out/$name.app"
  codesign --verify --strict "$out/$name.app"
done
echo "$out"
