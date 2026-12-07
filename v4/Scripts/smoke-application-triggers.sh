#!/bin/zsh
set -euo pipefail

root="${0:A:h:h}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/kc-application-triggers.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
fixture="$scratch/Application Trigger Fixture.app"
mkdir -p "$fixture/Contents/MacOS"
plist="$fixture/Contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string "com.zenangst.${scratch:t}" "$plist"
plutil -insert CFBundleName -string 'Application Trigger Fixture' "$plist"
plutil -insert CFBundleExecutable -string Fixture "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
swiftc -parse-as-library "$root/Scripts/WindowFillSmokeFixture.swift" -o "$fixture/Contents/MacOS/Fixture"
codesign --force --sign - "$fixture"
sw_vers
KC_APPLICATION_TRIGGER_FIXTURE="$fixture" \
  swift test --package-path "$root/Triggers/ApplicationTriggers" \
    --configuration "${CONFIGURATION:-debug}" --filter liveInstallationObservesDisposableApplication
