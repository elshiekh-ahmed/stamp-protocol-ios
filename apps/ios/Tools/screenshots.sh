#!/usr/bin/env bash
# Builds the dev app, runs it in the iPhone simulator with demo data, and saves a screenshot of every tab
# (light and dark) to .build/screenshots/<label>/. Used to look at the design while changing it.
#
#   Tools/screenshots.sh [label]          label defaults to the current git commit
#   SIM="iPhone 17" Tools/screenshots.sh  pick another simulator
set -euo pipefail
cd "$(dirname "$0")/.."

label="${1:-$(git rev-parse --short HEAD)}"
sim="${SIM:-iPhone 17 Pro}"
out=".build/screenshots/${label}"
derived=".build/screenshots-derived"
bundle=com.joeyy.customer.dev
mkdir -p "$out"

xcrun simctl boot "$sim" 2>/dev/null || true
# (simctl bootstatus can hang forever, so wait for "Booted" in the device list instead.)
for _ in $(seq 60); do
  xcrun simctl list devices booted | grep -q "${sim} (" && break
  sleep 1
done

xcodebuild build -quiet -project JOEYY.xcodeproj -scheme JOEYY -configuration Debug \
  -destination "platform=iOS Simulator,name=${sim}" -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO >/dev/null
xcrun simctl install "$sim" "${derived}/Build/Products/Debug-iphonesimulator/JOEYY.app"

for appearance in light dark; do
  xcrun simctl ui "$sim" appearance "$appearance"
  for tab in home search redeemed tap you; do
    xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1 || true
    xcrun simctl launch "$sim" "$bundle" -ui-testing -reset-demo -skip-welcome -start-tab "$tab" >/dev/null
    sleep "${WAIT:-8}"
    xcrun simctl io "$sim" screenshot "${out}/${tab}-${appearance}.png" >/dev/null 2>&1
  done
done
# The first-launch welcome screen.
xcrun simctl ui "$sim" appearance light
xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1 || true
xcrun simctl launch "$sim" "$bundle" -ui-testing -reset-demo >/dev/null
sleep "${WAIT:-8}"
xcrun simctl io "$sim" screenshot "${out}/welcome-light.png" >/dev/null 2>&1

echo "$out"
