## Context

The previous agent's last fix (team-prefixed App Group, CodexBar #533) did not make "ADP Master" appear in the widget gallery. This pass is diagnosis only. Below are the evidence and the fix it points to.

## Evidence (read-only commands, run 2026-11-02)

1. **Registration is fine.** `pluginkit -m -v -D` shows one record at `/Applications/ADP Master.app/.../ADPMasterWidgetExtension.appex`. Signing team is `Y5M72SD82P` and `codesign --verify --deep --strict` passes.
2. **Plist and entitlements match a working widget.** Stats `WidgetsExtension.appex` has the same keys: `NSExtensionPointIdentifier`, `XPC!`, `app-sandbox`, and a team-prefixed group.
3. **The previous diagnostic command was broken.** In zsh, `log` is a shell builtin, so `log show …` printed nothing. This is why no chronod evidence was ever found. Use `/usr/bin/log`.
4. **The real trace (`/usr/bin/log show`, 17:17:46):**
   - chronod: `Created new process ExtensionProcess: bundleID: com.legallais.adpmaster.widget … pid: 14082`
   - containermanagerd: `requesting [Y5M72SD82P.com.legallais.adpmaster]: APPROVED`. **So the App Group is NOT the problem.** Fix #5 is harmless but was not the cause.
   - secinitd: `AppSandbox request successful`
   - launchd: **`exited due to exit(0), ran for 38ms`**. This is a clean return, not a crash, so there is no crash report.
   - chronod: `getAllDescriptors error … Code=4099 connection … invalidated`, then `query failed - will try lazy reload later`. No descriptors, so nothing appears in the gallery.
5. **Root cause: the Mach-O entry point.**
   - Stats arm64: `LC_MAIN entryoff 23920`, which is `0x100005d70`. `otool -IV` shows `0x0000000100005d70 … _NSExtensionMain`. So the entry point is the `_NSExtensionMain` stub. Gemini also imports `_NSExtensionMain`.
   - Ours: `LC_MAIN entryoff 160672`, which is `0x1000273a0`, the Swift `_main` (`nm`: `T _main`). There is no `_NSExtensionMain` import at all.
   - Xcode links every app extension with `-e _NSExtensionMain`. SwiftPM does not. Without that entry point, the process never starts the ExtensionKit XPC listener. Swift `main` returns, the process exits 0, and chronod's connection drops.
6. **Second bug (shows up once the gallery works):**
   - The app writes the snapshot to the group container: `Sources/ADPMaster/WidgetSnapshot.swift:99-102`, `containerURL(forSecurityApplicationGroupIdentifier:)`.
   - The widget still reads `FileManager.urls(for: .applicationSupportDirectory)`, which is its own sandbox container: `Sources/ADPMasterWidget/ADPMasterWidget.swift:113-120`.
   - So the widget would always render "Non connecté". The doc claims "both processes resolve containerURL", which is false for the widget.

## Goal
Make chronod get descriptors from the extension, so the widget appears in the gallery and shows real snapshot data.

## Approach
Copy what Xcode does: add the `-e _NSExtensionMain` linker flag to the widget target only. Keep `@main WidgetBundle`, because Xcode-built widgets have both. Make the widget read from the same group-container path as the app. Correct the docs. No other changes: signing and entitlements are already correct.

## File Changes

- **Modify** `native-app/Package.swift`, target `ADPMasterWidget` (lines 30-34). Add:
  ```swift
  linkerSettings: [
      // Xcode links app extensions with this entry point; without it Swift `main`
      // returns, the process exits 0 and chronod never gets widget descriptors.
      .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])
  ]
  ```
  `unsafeFlags` is allowed in the root package.
- **Modify** `native-app/Sources/ADPMasterWidget/ADPMasterWidget.swift:113-120`. In `SnapshotFile.url`, use `FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "Y5M72SD82P.com.legallais.adpmaster")`. If that returns nil, fall back to the current `applicationSupportDirectory` base. Then append `Library/Application Support/ADPMaster/snapshot.json`, which mirrors `WidgetSnapshotStore.directoryURL`. Update the doc comment.
- **Modify** `native-app/make-app.sh`. Fix the stale header comments: "No App Group is needed" at lines 27-31 and "No App Group" at lines 115-117. Mention that the entry point comes from Package.swift.
- **Modify** `docs/WIDGET-TROUBLESHOOTING.md`:
  - Add requirement #6: entry point `_NSExtensionMain`, with this evidence.
  - Mark #5 as "required for the shared container, but not the gallery cause".
  - Replace `log show` with `/usr/bin/log show` and note the zsh builtin trap.
  - Add the `otool` entry-point check.
  - Fix the snapshot-channel claim.

## Implementation Steps
Delegate the edits to a subagent, as AGENTS.md requires.
1. Package.swift linker flag.
2. Widget snapshot path.
3. make-app.sh comments and the troubleshooting doc.
4. Run `./make-app.sh`, quit the app, copy the bundle to `/Applications`, run `lsregister -f`, open the app, run `killall chronod Dock`.

## Acceptance Criteria
- `nm -u ".../ADPMasterWidgetExtension" | grep _NSExtensionMain` prints `_NSExtensionMain`.
- The `LC_MAIN` entryoff address equals the `_NSExtensionMain` stub address from `otool -IV`.
- After the gallery opens, `/usr/bin/log show --last 5m --predicate 'eventMessage CONTAINS "adpmaster.widget"'` has no `exited due to exit(0)` and no `getAllDescriptors error`.
- "ADP Master" appears under Desktop → Modifier les widgets.
- With the app signed in, the placed widget shows a remaining time, not "Non connecté". Check that `~/Library/Group Containers/Y5M72SD82P.com.legallais.adpmaster/Library/Application Support/ADPMaster/snapshot.json` exists.
- The build has 0 warnings and the tests stay green (39/39).

## Verification
- Run `swift build -c release` through `make-app.sh`. Run the tests the user's way (IDE preferred).
- Run the `otool`/`nm` checks above on the built binary.
- While the gallery is open, run `ps -axo comm | grep ADPMasterWidget`. The process should stay alive, like Stats and Gemini do.

## Risks & Mitigations
- **The process launches but `WidgetBundle` is not found under `_NSExtensionMain`.** Check the logs for `getAllDescriptors` returning empty. Then compare with Stats: `-application_extension` (Swift `-application-extension` plus linker `-application_extension`). Add it only if needed.
- **A stale `build/` path breaks registration.** Copy to `/Applications` and re-register on every rebuild, as the existing doc gotcha says.
