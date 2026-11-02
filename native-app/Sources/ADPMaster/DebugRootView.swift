// DebugRootView.swift — root of the debug-mode window (debug builds only).
//
// The whole file is behind `DEBUG_MODE`, which `Package.swift` defines for the
// ADPMaster target in the debug configuration only: release binaries compile it
// away entirely (nothing here ships).
//
// The window is the *real* popover UI next to an offline control sidebar, both
// sharing the same `AppState`. The popover layout is not refactored: it keeps its
// own 340 pt frame, so what the sidebar drives is exactly what ships.

#if DEBUG_MODE
import SwiftUI

struct DebugRootView: View {
    var body: some View {
        HSplitView {
            DebugSidebarView()
                .frame(minWidth: 280, idealWidth: 300, maxWidth: 380)

            ZStack(alignment: .top) {
                DebugPalette.canvas

                PopoverView()
                    .padding(.vertical, 12)
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 660, minHeight: 520)
        .preferredColorScheme(.dark)
    }
}
#endif
