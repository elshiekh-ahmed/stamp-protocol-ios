#!/bin/bash
# Builds the prod app (scheme "JOEYY Prod", configuration Production) for the simulator and checks that none of the
# dev app's demo tools made it in. Run from apps/ios.
# Swift keeps strings longer than 15 bytes as plain text in the binary, so each one below is longer than that.
# The last check proves the search works: a prod-only string must be found.
set -uo pipefail

xcodebuild build -project JOEYY.xcodeproj -scheme "JOEYY Prod" -configuration Production \
  -sdk iphonesimulator -destination "generic/platform=iOS Simulator" -derivedDataPath DerivedDataProd \
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO > prod-build.log 2>&1
status=$?
grep -E "error:|\*\* " prod-build.log | head -80
[ $status -eq 0 ] || exit $status

APP=DerivedDataProd/Build/Products/Production-iphonesimulator/JOEYY.app
BINARY="$APP/JOEYY"
[ -f "$BINARY" ] || { echo "::error::No prod binary at $BINARY"; exit 1; }

id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
name=$(/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$APP/Info.plist")
echo "Built $name ($id)"
[ "$id" = "com.joeyy.customer" ] || { echo "::error::The prod app's bundle ID is $id, not com.joeyy.customer."; exit 1; }
[ "$name" = "JOEYY" ] || { echo "::error::The prod app is named $name, not JOEYY."; exit 1; }

failed=0
while IFS= read -r text; do
  [ -n "$text" ] || continue
  if grep -aqF "$text" "$BINARY"; then
    echo "::error::The prod app still contains the demo text \"$text\"."
    failed=1
  fi
done <<'EOF'
Queue demo stamp
Explore a sample
Load Norema Cafe sample
Replace with sample
Norema Cafe, with fictional activity
Local demo. Rewards are not valid in store.
v1/dev/businesses
Searching test businesses
Just a name. No sign-in
Customers in JOEYY Dev can search for this business
Your photo is uploaded when you publish.
com.joeyy.dev.test-businesses
EOF

grep -aqF "Tap your phone on the JOEYY stand at the counter to collect a stamp." "$BINARY" ||
  { echo "::error::The prod-only text is missing, so this check can't see the binary's strings."; failed=1; }
[ $failed -eq 0 ] && echo "The prod app has no demo tools."
exit $failed
