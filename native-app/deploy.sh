#!/bin/bash
# Build ADP Master (Release, ad-hoc "Sign to Run Locally") and install it to /Applications.
#
# Usage: ./deploy.sh
#
# No automatic signing, no provisioning profile, no Apple ID and no team are
# needed: the app is ad-hoc signed (CODE_SIGN_IDENTITY="-") with no entitlements,
# so nothing expires. Debug builds (windowed debug app): use Xcode, ⌘R.
#
# Each run quits the running app and relaunches the new build.
# Logs go to stdout, which `open` detaches; to see them, run instead:
#   "/Applications/ADP Master.app/Contents/MacOS/adp-master"

set -euo pipefail
cd "$(dirname "$0")"

xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY="-" -quiet build

osascript -e 'quit app "ADP Master"' 2>/dev/null || true
# Give the app a moment to actually exit before replacing its bundle: deleting
# a running bundle confuses LaunchServices (-600 on the next open).
for _ in $(seq 1 20); do
    pgrep -f "/Applications/ADP Master.app/Contents/MacOS/ADP Master" >/dev/null || break
    sleep 0.2
done
rm -rf "/Applications/ADP Master.app"
cp -R "build/DerivedData/Build/Products/Release/ADP Master.app" /Applications/
# Replacing the bundle in place leaves a stale LaunchServices record; `open`
# then fails with -600 (procNotFound). Re-register before launching.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister
"$LSREGISTER" -f "/Applications/ADP Master.app"
open "/Applications/ADP Master.app"
echo "Deployed: /Applications/ADP Master.app"
