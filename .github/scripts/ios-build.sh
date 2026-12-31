#!/bin/bash
# Picks an iPhone simulator, boots it while the app builds, and builds for testing.
# Run from apps/ios. Writes udid=<id> to $GITHUB_OUTPUT. Exits non-zero only if the build fails.
#   ios-build.sh               build for testing into DerivedData (products + .xctestrun)
#   ios-build.sh --boot-only   only boot a simulator, for a job that tests an already built app
# On a fresh macos-26 runner the first simulator boot takes minutes, and xcodebuild waits on it too
# (measured: booting after a 33-second cached build took 6 minutes; alongside it, under 2), so the
# boot starts first. The build targets any simulator, arm64 only like the runners. Xcode's
# compilation cache is on (DerivedData/CompilationCache.noindex): CI restores it from an earlier run,
# so unchanged files aren't compiled again.
set -uo pipefail
SECONDS=0

UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    if "iOS" not in runtime:
        continue
    for device in devices[runtime]:
        if device["name"].startswith("iPhone"):
            print(device["udid"])
            sys.exit(0)
sys.exit("No available iPhone simulator")
')
[ -n "$UDID" ] || exit 1
echo "udid=$UDID" >> "${GITHUB_OUTPUT:-/dev/null}"
echo "Chose simulator $UDID in ${SECONDS}s"

# Launching an app once the simulator is up warms it, so the first test launch is faster.
xcrun simctl boot "$UDID" 2>/dev/null || true
( xcrun simctl bootstatus "$UDID" -b && date -u +"Booted at %H:%M:%S" \
    && xcrun simctl launch "$UDID" com.apple.Preferences \
    && sleep 20 && xcrun simctl terminate "$UDID" com.apple.Preferences ) > bootstatus.log 2>&1 &
BOOT_PID=$!

status=0
if [ "${1:-}" != --boot-only ]; then
  SECONDS=0
  xcodebuild build-for-testing -project JOEYY.xcodeproj -scheme JOEYY \
    -destination "generic/platform=iOS Simulator" ARCHS=arm64 -derivedDataPath DerivedData \
    -showBuildTimingSummary COMPILER_INDEX_STORE_ENABLE=NO COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES 2>&1 \
    | perl -MPOSIX -pe '$|=1; print strftime("[%H:%M:%S] ", gmtime)' > build.log
  status=${PIPESTATUS[0]}
  grep -E "error:|warning: .*(Swift 6|concurren|Sendable)|\*\* " build.log | head -80
  echo "Compilation cache: $(grep -ci 'cache hit' build.log) hits, $(grep -ci 'cache miss' build.log) misses"
  sed -n '/Build Timing Summary/,$p' build.log | head -25
  echo "Build took ${SECONDS}s"
fi

SECONDS=0
wait "$BOOT_PID" || tail -5 bootstatus.log
grep -h '^Booted at' bootstatus.log
echo "Simulator ready ${SECONDS}s after the build"
exit $status