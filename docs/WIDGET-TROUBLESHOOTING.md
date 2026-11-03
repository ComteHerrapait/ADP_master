# Widget troubleshooting — macOS widget gallery (ADP Master)

Last updated: 2026-11-02 · Machine: macOS 26, Mac M4 Pro. Symptom chased here: the widget extension is registered (`pluginkit` sees it) but "ADP Master" never appears in *Desktop → right-click → Modifier les widgets*.

## Requirement checklist (each item below was discovered by failing without it)

| # | Requirement | Fix | Evidence |
|---|---|---|---|
| 1 | Bundle structure: appex at `Contents/PlugIns/ADPMasterWidgetExtension.appex`, `CFBundlePackageType = XPC!`, `Contents/PkgInfo` = `XPC!`, `NSExtension → NSExtensionPointIdentifier = com.apple.widgetkit-extension`, `CFBundleSupportedPlatforms = [MacOSX]`, `CFBundleInfoDictionaryVersion = 6.0`, bundle id prefixed by the app's (`com.legallais.adpmaster.widget`) | the Xcode project (`ADPMasterWidgetExtension` target, embedded by the app target) generates all of it | registered only after #2–#4 |
| 2 | **Apple-anchored signing identity** — ad-hoc (`codesign -s -`) AND untrusted self-signed certs are silently rejected by `pkd` (extension never registers) | Xcode → Settings → Accounts → Apple ID → Manage Certificates → **Apple Development** | `security find-identity -v -p codesigning` must list it |
| 3 | **WWDR intermediate** — a fresh Apple Development cert is "invalid" until its chain can build: import the matching WWDR CER from <https://www.apple.com/certificateauthority/> into the login keychain (this cert needed **G3**: `AppleWWDRCAG3.cer`) | `security import AppleWWDRCAG3.cer -k ~/Library/Keychains/login.keychain-db -A` | identity flips from 0 → 1 *valid* identities |
| 4 | **Sandbox entitlement** — macOS 26 refuses to register unsandboxed widget extensions | appex signed with `com.apple.security.app-sandbox = true` | registration appears in `pluginkit` only after this |
| 5 | **Team-prefixed App Group on BOTH app and widget** — required for the shared snapshot container. Unprefixed groups are rejected on macOS 26 ("Group containers identifiers should be prefixed by requestor's team ID"). **Not** the cause of the empty gallery here: `containermanagerd` logged the group as `APPROVED` (see #6) | both bundles get `com.apple.security.application-groups = ["Y5M72SD82P.com.legallais.adpmaster"]` | reference case: **CodexBar issue #533** (similar symptom in that project) |
| 6 | **Mach-O entry point must be `_NSExtensionMain`** — Xcode links app extensions with `-e _NSExtensionMain`, which starts the ExtensionKit XPC listener. SwiftPM links Swift `_main` as `LC_MAIN`: `main` returns, the process exits 0 and `chronod` never gets widget descriptors. No crash report (clean exit) | `Package.swift` → `ADPMasterWidget` `linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]` (keep `@main WidgetBundle`) | Stats `WidgetsExtension.appex` arm64: `LC_MAIN entryoff 23920` = `0x100005d70`, and `otool -IV` shows that address is the `_NSExtensionMain` stub. Ours: `entryoff 160672` = `0x1000273a0` = Swift `_main` (`nm`: `T _main`), no `_NSExtensionMain` import. Log trace: chronod `Created new process ExtensionProcess … com.legallais.adpmaster.widget` → containermanagerd group `APPROVED` → secinitd `AppSandbox request successful` → launchd `exited due to exit(0), ran for 38ms` → chronod `getAllDescriptors error … Code=4099 … invalidated` → `query failed - will try lazy reload later` |

## Entry-point check (#6)

```bash
BIN="<appex>/Contents/MacOS/ADPMasterWidgetExtension"
otool -l "$BIN" | grep -A3 LC_MAIN          # entryoff + 0x100000000 = entry address
otool -IV "$BIN" | grep _NSExtensionMain    # stub address must equal the entry address
nm -u "$BIN" | grep _NSExtensionMain        # must be imported (undefined symbol)
```

## Logs

In zsh `log` is a shell builtin, so plain `log show` prints nothing — always call `/usr/bin/log`.

```bash
/usr/bin/log show --last 5m --info --debug \
  --predicate 'process IN {"chronod","containermanagerd","secinitd","launchd"} AND eventMessage CONTAINS[c] "adpmaster"'
/usr/bin/log show --last 5m --predicate 'process == "chronod" AND eventMessage CONTAINS "getAllDescriptors"'
```

## Signing commands (Xcode automatic signing does this; manual equivalent for reference)

```bash
ID=$(security find-identity -v -p codesigning | grep -m1 "Apple Development" | awk -F'"' '{print $2}')
codesign --force --sign "$ID" --entitlements "native-app/WidgetExtension/ADP Master Widget.entitlements" "<APP>/Contents/PlugIns/ADPMasterWidgetExtension.appex"
codesign --force --sign "$ID" --entitlements "native-app/App/ADP Master.entitlements"                 "<APP>"
```

No ad-hoc fallback: without an identity the Xcode build fails. Check the result with `codesign -d --entitlements - "/Applications/ADP Master.app"`.

## Snapshot data channel (app → widget)

- The app (`WidgetSnapshotStore`) writes and the widget (`SnapshotFile`, a mirrored copy) reads `FileManager.containerURL(forSecurityApplicationGroupIdentifier: "Y5M72SD82P.com.legallais.adpmaster")` + `Library/Application Support/ADPMaster/snapshot.json` → `~/Library/Group Containers/Y5M72SD82P.com.legallais.adpmaster/Library/Application Support/ADPMaster/snapshot.json`. (Earlier the widget read its own sandbox Application Support instead — a mismatch, now fixed.)
- Fallback if the group does not resolve: the widget's own sandbox container (`~/Library/Containers/com.legallais.adpmaster.widget/Data/Library/Application Support/ADPMaster/…`). The app builds that path explicitly; the sandboxed widget gets it from `homeDirectoryForCurrentUser`.
- The widget NEVER touches ADP (no network, no cookies). Snapshot = times/ints/lang only.
- The widget is display-only: a tap opens `adpmaster://open` (raises the app). Punching happens only from the popover.

## Registration / gallery refresh

```bash
# register (or just launch the app once from the bundle)
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/ADP Master.app"
open "/Applications/ADP Master.app"

# verify
pluginkit -m -v -D | grep -i adp            # one record, /Applications path, no stale duplicates
pluginkit -m -i com.legallais.adpmaster.widget

# refresh the gallery stack (Dock is the Desktop widget gallery host)
killall Dock NotificationCenter ControlCenter chronod
```

## Gotchas

- Run the widget only from `/Applications/ADP Master.app`: `./deploy.sh` quits the app, replaces that bundle and relaunches it (which re-registers the extension). Running a copy from another path (e.g. Xcode's DerivedData) registers a second, stale path that can silently break the desktop widget.
- Duplicate pluginkit records (old paths) confuse discovery: `pluginkit -r <path-to-appex>` to purge.
- macOS may need the widget to run once before its container exists — the app creates it on first snapshot write.

## Unverified at the time of writing

- Gallery listing after applying fix #6 (the last change) — not yet confirmed by the user.
- Control test: does **Gemini** (a working third-party widget) appear in the same gallery? If Gemini also fails to appear, the problem is system-level, not this app.
- If the gallery shows the widget but it renders "Non connecté": snapshot channel — check the group container file exists after opening the app popover once.
