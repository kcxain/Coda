import Combine
import SwiftUI

#if os(macOS)
public struct CodaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    public init() {}

    public var body: some Scene {
        Window("Coda", id: "main") {
            MainWindowSceneContent()
                .environmentObject(PlayerService.shared)
                .environmentObject(AccountStore.shared)
                .environmentObject(SettingsManager.shared)
                .environmentObject(ToastCenter.shared)
                .tint(Theme.accent)
                .frame(minWidth: WindowLayout.minimumWidth,
                       minHeight: Theme.Layout.minWindowHeight)
        }
        .defaultSize(width: Theme.Layout.defaultWindowWidth,
                     height: Theme.Layout.defaultWindowHeight)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton()
            }

            // Settings live in the main window's content column, like iPad.
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    _ = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
                    NotificationCenter.default.post(name: .showSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CoverFlowToggleCommands()
            PlaybackCommands()
        }
    }
}

/// Isolates appearance observation from `CodaApp.body` so root scene
/// construction never subscribes to `PlayerService`, `AccountStore`, or `ToastCenter`.
private struct MainWindowSceneContent: View {
    @ObservedObject private var appearanceState = AppAppearanceState.shared

    var body: some View {
        MainWindow()
            .preferredColorScheme(appearanceState.colorScheme)
    }
}

@MainActor
private final class AppAppearanceState: ObservableObject {
    static let shared = AppAppearanceState()
    @Published private(set) var colorScheme: ColorScheme?
    private var cancellable: AnyCancellable?

    private init() {
        let settings = SettingsManager.shared
        colorScheme = settings.appearance.colorScheme
        cancellable = settings.$appearance
            .map(\.colorScheme)
            .removeDuplicates()
            .sink { [weak self] in self?.colorScheme = $0 }
    }
}

@MainActor
private final class CoverFlowMenuState: ObservableObject {
    static let shared = CoverFlowMenuState()
    @Published private(set) var wideCoverFlowEnabled: Bool
    private var cancellable: AnyCancellable?

    private init() {
        let settings = SettingsManager.shared
        wideCoverFlowEnabled = settings.wideCoverFlowEnabled
        cancellable = settings.$wideCoverFlowEnabled
            .removeDuplicates()
            .sink { [weak self] in self?.wideCoverFlowEnabled = $0 }
    }
}

private struct CoverFlowToggleCommands: Commands {
    @ObservedObject private var state = CoverFlowMenuState.shared

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button(state.wideCoverFlowEnabled ? String(localized: "切换为一般样式") : String(localized: "切换为封面流")) {
                NotificationCenter.default.post(name: .toggleCoverFlow, object: nil)
            }
            .keyboardShortcut("\\", modifiers: .command)
        }
    }
}

@MainActor
private final class PlaybackMenuState: ObservableObject {
    struct Snapshot: Equatable {
        var hasCurrentTrack: Bool
        var isPlaying: Bool
        var isCurrentTrackLiked: Bool
    }

    static let shared = PlaybackMenuState()
    @Published private(set) var snapshot: Snapshot
    private var cancellables: Set<AnyCancellable> = []

    private var currentTrackID: Int?
    private var isPlayingValue: Bool

    private init() {
        let player = PlayerService.shared
        currentTrackID = player.currentTrack?.id
        isPlayingValue = player.isPlaying
        snapshot = Snapshot(
            hasCurrentTrack: currentTrackID != nil,
            isPlaying: isPlayingValue,
            isCurrentTrackLiked: currentTrackID.map { AccountStore.shared.isLiked($0) } ?? false
        )
        player.$currentTrack
            .map { $0?.id }
            .removeDuplicates()
            .sink { [weak self] trackID in
                guard let self else { return }
                self.currentTrackID = trackID
                self.sync()
            }
            .store(in: &cancellables)
        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self] playing in
                guard let self else { return }
                self.isPlayingValue = playing
                self.sync()
            }
            .store(in: &cancellables)
        AccountStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
            .store(in: &cancellables)
    }

    private func sync() {
        let next = Snapshot(
            hasCurrentTrack: currentTrackID != nil,
            isPlaying: isPlayingValue,
            isCurrentTrackLiked: currentTrackID.map { AccountStore.shared.isLiked($0) } ?? false
        )
        if next != snapshot { snapshot = next }
    }
}

private struct PlaybackCommands: Commands {
    @ObservedObject private var state = PlaybackMenuState.shared
    @ObservedObject private var shortcuts = ShortcutManager.shared

    var body: some Commands {
        CommandMenu("播放") {
            Button(state.snapshot.isPlaying ? String(localized: "暂停") : String(localized: "播放")) {
                PlayerService.shared.togglePlayPause()
            }
            .disabled(!state.snapshot.hasCurrentTrack)

            Button("下一首") { PlayerService.shared.next() }
                .keyboardShortcut(shortcuts.shortcut(for: .nextTrack, isGlobal: false).keyboardShortcut)
            Button("上一首") { PlayerService.shared.previous() }
                .keyboardShortcut(shortcuts.shortcut(for: .previousTrack, isGlobal: false).keyboardShortcut)

            Divider()

            // One shortcut for the whole queue-order cycle, like the button
            // it mirrors: ⇧⌘S walks 列表 → 随机 → AutoMix → 列表, and the
            // third stop is simply absent where it could do nothing.
            Button("播放顺序") { PlayerService.shared.cycleQueueOrder() }
                .keyboardShortcut(shortcuts.shortcut(for: .cycleQueueOrder, isGlobal: false).keyboardShortcut)
            Button("循环模式") { PlayerService.shared.cycleRepeatMode() }
                .keyboardShortcut(shortcuts.shortcut(for: .cycleRepeatMode, isGlobal: false).keyboardShortcut)

            Divider()

            SleepTimerMenu(player: PlayerService.shared)

            Divider()

            Button(state.snapshot.isCurrentTrackLiked ? String(localized: "取消喜欢") : String(localized: "喜欢")) {
                if let track = PlayerService.shared.currentTrack {
                    Task { await AccountStore.shared.toggleLike(trackID: track.id) }
                }
            }
            .keyboardShortcut(shortcuts.shortcut(for: .toggleLike, isGlobal: false).keyboardShortcut)
            .disabled(!state.snapshot.hasCurrentTrack)

            Button("歌词") {
                let player = PlayerService.shared
                player.activePanel = player.activePanel == .lyrics ? nil : .lyrics
            }
            .keyboardShortcut(shortcuts.shortcut(for: .toggleLyrics, isGlobal: false).keyboardShortcut)

            Button("播放队列") {
                let player = PlayerService.shared
                player.activePanel = player.activePanel == .queue ? nil : .queue
            }
            .keyboardShortcut(shortcuts.shortcut(for: .toggleQueue, isGlobal: false).keyboardShortcut)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    private var keyMonitor: Any?
    private var appearanceObserver: AnyCancellable?
    /// Installed by the SwiftUI main scene. Calling it recreates the scene
    /// when its NSWindow was released after the user closed the last window.
    var openMainWindow: (() -> Void)?
    /// The single main window, captured by `MainWindowConfigurator`. Its close
    /// interceptor hides (orders out) the window instead of destroying the
    /// single-instance `Window` scene, so we can always bring it back here.
    weak var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NativePlatforms.registerAll()
        RunLog.recordLaunch()
        PerformanceMonitor.shared.start()
        // Drive NSApp.appearance from the setting so the NATIVE window chrome
        // (both main and Settings window titlebars/forms) tracks it. SwiftUI's
        // `.preferredColorScheme` alone doesn't reliably revert the native
        // titlebar when switching a fixed theme back to "follow system" (#94).
        applyAppearance(SettingsManager.shared.appearance.colorScheme)
        appearanceObserver = SettingsManager.shared.$appearance
            .map(\.colorScheme)
            .removeDuplicates()
            .sink { [weak self] scheme in self?.applyAppearance(scheme) }
        // App-internal shortcut monitoring (local monitor).
        // Global hotkeys are handled by GlobalHotKeyManager via Carbon Event Hot Key API.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            Self.interceptKeyEvent(event)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        RunLog.info(.app, "退出应用")
        PlayerService.shared.checkpointPlayback()
        PlaybackStateStorage.flush()
    }

    private var finishingPlaybackReport = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !finishingPlaybackReport else { return .terminateLater }
        finishingPlaybackReport = true
        Task { @MainActor in
            await PlayerService.shared.finishPlaybackReporting()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Deliver recording input before playback shortcuts or menu key equivalents consume it.
    @MainActor
    static func interceptKeyEvent(_ event: NSEvent) -> NSEvent? {
        if let recorder = event.window?.firstResponder as? ShortcutRecorderView.RecorderNSView {
            recorder.keyDown(with: event)
            return nil
        }
        // Outside recording, unmodified Esc closes the immersive playback page.
        if event.keyCode == 53,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           PlayerService.shared.showNowPlaying {
            PlayerService.shared.showNowPlaying = false
            return nil
        }
        return ShortcutManager.shared.handleKeyEvent(event) ? nil : event
    }

    private func applyAppearance(_ scheme: ColorScheme?) {
        switch scheme {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil // follow system
        }
    }

    @MainActor
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        DockMenu.shared.makeMenu()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        // `MainWindowConfigurator` keeps the main window alive on close
        // (orders it out rather than destroying the scene), so it is normally
        // still around — just hidden and/or miniaturised, and possibly behind
        // other windows. Restore and front it. Only if it truly no longer
        // exists do we ask SwiftUI to recreate the scene.
        if let window = mainWindow {
            if window.isMiniaturized {
                // AppKit owns the complete Dock restore transition. Ordering
                // front here exposes the real surface before its Genie snapshot.
                window.deminiaturize(nil)
                return false
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else if let openMainWindow {
            openMainWindow()
        } else {
            return true
        }
        // Fully handled above; returning `false` prevents AppKit from also
        // enqueuing another SwiftUI scene request (which re-created #58's
        // duplicate window).
        return false
    }
}
#endif
