#!/bin/bash
# Wrap the SwiftPM executables into a minimal .app bundle (no Xcode project needed).
#
# Usage:
#   ./make-app.sh            # release build
#   ./make-app.sh debug      # debug build
#
# ADP Master is a menu-bar app (LSUIElement): it has no Dock icon and no main
# window. The login window only appears while a session is needed.
#
# P2 adds a WidgetKit extension, embedded the way Xcode would do it:
#   ADP Master.app/Contents/PlugIns/ADPMasterWidgetExtension.appex
# The widget reads the snapshot JSON the app writes and its Pointer button only
# opens `adpmaster://punch` — the app's confirmation window. The URL scheme is
# declared in the app's Info.plist.
#
# SIGNING (required for the widget): macOS refuses to register a widget
# extension that is unsigned or ad-hoc signed, and refuses an UNSANDBOXED .appex
# as well. This script therefore:
#   - generates the .appex entitlements (`com.apple.security.app-sandbox`), and
#   - signs the .appex first (with those entitlements), then the app,
#     with the first "Apple Development" identity found in the keychain.
# Add your Apple ID once in Xcode → Settings → Accounts so such an identity
# exists. Without one the script falls back to ad-hoc (`--sign -`): the app still
# runs, but the widget will NOT appear in the widget gallery.
#
# SNAPSHOT PATH: the app writes and the widget reads
# <group container>/Library/Application Support/ADPMaster/snapshot.json, where the
# group container is the team-prefixed App Group Y5M72SD82P.com.legallais.adpmaster
# (~/Library/Group Containers/Y5M72SD82P.com.legallais.adpmaster). Both the app and
# the widget are signed with that application-groups entitlement (see below).
# Fallback if the group does not resolve: the widget's sandbox container
# (~/Library/Containers/com.legallais.adpmaster.widget/Data/...).
#
# This is not a Developer ID signature: no notarization, no distribution outside
# this machine. That would need a paid account and a Developer ID certificate.
#
# Run it with stdout attached so the login flow log is visible:
#   "./build/ADP Master.app/Contents/MacOS/adp-master"
# (`open` would detach stdout from your terminal.)

set -euo pipefail

cd "$(dirname "$0")"
CONFIG="${1:-release}"

VERSION="0.3.0"
BUILD="1"

swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

# The widget product is named ADPMasterWidgetExtension; fall back to the target
# name in case a future SwiftPM renames the artifact.
WIDGET_BIN="$BIN_DIR/ADPMasterWidgetExtension"
if [ ! -x "$WIDGET_BIN" ]; then
    WIDGET_BIN="$BIN_DIR/ADPMasterWidget"
fi
if [ ! -x "$WIDGET_BIN" ]; then
    echo "error: widget binary not found in $BIN_DIR" >&2
    exit 1
fi

APP="build/ADP Master.app"
APPEX="$APP/Contents/PlugIns/ADPMasterWidgetExtension.appex"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APPEX/Contents/MacOS"
cp "$BIN_DIR/adp-master" "$APP/Contents/MacOS/adp-master"
cp "$WIDGET_BIN" "$APPEX/Contents/MacOS/ADPMasterWidgetExtension"

# LaunchServices expects PkgInfo in every bundle (Xcode always generates them).
printf 'APPL????' > "$APP/Contents/PkgInfo"
printf 'XPC!' > "$APPEX/Contents/PkgInfo"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>fr</string>
    <key>CFBundleExecutable</key>
    <string>adp-master</string>
    <key>CFBundleIdentifier</key>
    <string>com.legallais.adpmaster</string>
    <key>CFBundleName</key>
    <string>ADP Master</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.legallais.adpmaster</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>adpmaster</string>
            </array>
        </dict>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

# Widget extension: same shape Xcode generates (XPC bundle + WidgetKit extension
# point). The snapshot file in the shared App Group container is the only
# app → widget channel. The binary's `_NSExtensionMain` entry point (what Xcode
# uses for extensions; a plain Swift `main` exits at once) comes from the
# ADPMasterWidget linkerSettings in Package.swift, not from this script.
cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>fr</string>
    <key>CFBundleDisplayName</key>
    <string>ADP Master</string>
    <key>CFBundleExecutable</key>
    <string>ADPMasterWidgetExtension</string>
    <key>CFBundleIdentifier</key>
    <string>com.legallais.adpmaster.widget</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ADPMasterWidgetExtension</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.widgetkit-extension</string>
    </dict>
</dict>
</plist>
PLIST

# Entitlements. The extension needs BOTH keys:
#   • sandbox — macOS refuses to register unsandboxed widget extensions;
#   • team-prefixed app group — macOS 26 kills the widget at gallery query time
#     if its group container is rejected (unprefixed groups are rejected), so
#     the group MUST be "<teamID>.com.legallais.adpmaster" (see CodexBar #533).
# The app gets the same group (no sandbox: it needs the OS cookie store and
# writes the snapshot into the group container).
mkdir -p build
APPEX_ENTITLEMENTS="build/ADPMasterWidgetExtension.entitlements"
APP_ENTITLEMENTS="build/ADPMasterApp.entitlements"
cat > "$APPEX_ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <key>com.apple.security.application-groups</key>
    <array>
        <string>Y5M72SD82P.com.legallais.adpmaster</string>
    </array>
</dict>
</plist>
PLIST
cat > "$APP_ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.application-groups</key>
    <array>
        <string>Y5M72SD82P.com.legallais.adpmaster</string>
    </array>
</dict>
</plist>
PLIST

# Signing, inside out: the nested .appex first (with its sandbox entitlement),
# then the app that contains it. A real "Apple Development" identity is what
# makes the widget register; ad-hoc is only a fallback for machines without one.
if command -v codesign >/dev/null 2>&1; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -m1 "Apple Development" \
        | awk -F'"' '{print $2}' || true)

    if [ -n "${IDENTITY:-}" ]; then
        echo "Signing identity: $IDENTITY"
        codesign --force --sign "$IDENTITY" --entitlements "$APPEX_ENTITLEMENTS" "$APPEX"
        codesign --force --sign "$IDENTITY" --entitlements "$APP_ENTITLEMENTS" "$APP"
    else
        echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" >&2
        echo "warning: no \"Apple Development\" signing identity found (keychain)." >&2
        echo "warning: falling back to AD-HOC signing — the app runs, but macOS will" >&2
        echo "warning: NOT register the widget: it will not appear in Modifier les" >&2
        echo "warning: widgets. Fix: Xcode → Settings → Accounts → add your Apple ID" >&2
        echo "warning: (Personal Team is enough), then re-run ./make-app.sh." >&2
        echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" >&2
        codesign --force --sign - --entitlements "$APPEX_ENTITLEMENTS" "$APPEX"
        codesign --force --sign - --entitlements "$APP_ENTITLEMENTS" "$APP"
    fi
else
    echo "warning: codesign not found — the widget extension will not register" >&2
fi

echo "Bundle ready: $APP"
echo "  widget: $APPEX"
echo "  entitlements: $APPEX_ENTITLEMENTS / $APP_ENTITLEMENTS"
echo "  snapshot: group container Y5M72SD82P.com.legallais.adpmaster → Library/Application Support/ADPMaster/snapshot.json"
echo "Run with logs: \"./$APP/Contents/MacOS/adp-master\""
echo "Widget: right-click the Desktop → Modifier les widgets → \"ADP Master\""
