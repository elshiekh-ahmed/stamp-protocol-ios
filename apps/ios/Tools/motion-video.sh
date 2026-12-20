#!/usr/bin/env bash
# Records the stamp animation in the iPhone simulator to .build/motion/<label>.mov, so the motion can be watched
# (and judged) without a phone. It builds the dev app and opens its motion lab, which punches a card until it's full,
# or with TAB=<home|search|redeemed|tap|you> films that tab instead.
#
#   Tools/motion-video.sh [label] [seconds]   label defaults to the current git commit, seconds to 16
#   TAB=tap Tools/motion-video.sh tap-hero 10
set -euo pipefail
cd "$(dirname "$0")/.."

label="${1:-$(git rev-parse --short HEAD)}"
seconds="${2:-16}"
sim="${SIM:-iPhone 17 Pro}"
derived=".build/screenshots-derived"
bundle=com.joeyy.customer.dev
mkdir -p .build/motion
out=".build/motion/${label}.mov"

xcrun simctl boot "$sim" 2>/dev/null || true
xcodebuild build -quiet -project JOEYY.xcodeproj -scheme JOEYY -configuration Debug \
  -destination "platform=iOS Simulator,name=${sim}" -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO >/dev/null
xcrun simctl install "$sim" "${derived}/Build/Products/Debug-iphonesimulator/JOEYY.app"
xcrun simctl ui "$sim" appearance "${APPEARANCE:-light}"

xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1 || true
rm -f "$out"
xcrun simctl io "$sim" recordVideo --codec=h264 --force "$out" >/dev/null 2>&1 &
recorder=$!
sleep 1
if [ -n "${TAB:-}" ]; then
  xcrun simctl launch "$sim" "$bundle" -ui-testing -reset-demo -skip-welcome -start-tab "$TAB" >/dev/null
else
  xcrun simctl launch "$sim" "$bundle" -ui-testing -reset-demo -skip-welcome -motion-lab >/dev/null
fi
sleep "$seconds"
kill -INT "$recorder"
wait "$recorder" 2>/dev/null || true

echo "$out"
