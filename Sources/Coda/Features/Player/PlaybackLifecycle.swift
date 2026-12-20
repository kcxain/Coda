#if os(macOS)
import Combine
#endif
import SwiftUI

struct PlaybackLifecycle: ViewModifier {
    #if !os(macOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    func body(content: Content) -> some View {
        content
            .task {
                await SyncService.shared.start()
                #if os(macOS)
                if !MainWindowVisibility.shared.isVisible {
                    await SyncService.shared.setForeground(false)
                }
                #endif
            }
            #if os(macOS)
            .onReceive(MainWindowVisibility.shared.$isVisible.removeDuplicates().dropFirst()) { visible in
                if visible { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(visible) }
            }
            #else
            .onChange(of: scenePhase) { phase in
                if phase == .active { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(phase == .active) }
            }
            #endif
    }
}
