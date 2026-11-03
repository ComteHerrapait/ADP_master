#!/bin/bash
# Build ADP Master (Release, Xcode automatic signing) and install it to /Applications.
#
# Usage: ./deploy.sh
#
# Signing, the provisioning profile and the keychain-access-groups entitlement
# all come from Xcode automatic signing (-allowProvisioningUpdates creates/renews
# the profile). Debug builds (windowed debug app): use Xcode, ⌘R.
#
# Each run quits the running app and relaunches the new build.
# Logs go to stdout, which `open` detaches; to see them, run instead:
#   "/Applications/ADP Master.app/Contents/MacOS/adp-master"

set -euo pipefail
cd "$(dirname "$0")"

xcodebuild -project ADPMaster.xcodeproj -scheme ADPMaster -configuration Release \
    -derivedDataPath build/DerivedData -allowProvisioningUpdates -quiet build

osascript -e 'quit app "ADP Master"' 2>/dev/null || true
rm -rf "/Applications/ADP Master.app"
cp -R "build/DerivedData/Build/Products/Release/ADP Master.app" /Applications/
open "/Applications/ADP Master.app"
echo "Deployed: /Applications/ADP Master.app"
