import SwiftUI
#if os(macOS)
import AppKit

/// Tracks wheel and trackpad scroll activity without publishing anything,
/// so hover handlers can suppress transient hover churn while scrolling fast
/// without ever getting permanently stuck in a "scrolling" state.
@MainActor
enum ScrollActivity {
    private static let activeTimeout: TimeInterval = 0.14
    private static let settleTimeout: TimeInterval = 0.06
    private static var lastScrollTime: TimeInterval = -.infinity
    private static var isWheelActive = false
    private static var monitor: Any?

    static var isScrolling: Bool {
        installIfNeeded()
        let elapsed = ProcessInfo.processInfo.systemUptime - lastScrollTime
        guard elapsed >= 0 else { return false }
        let limit = isWheelActive ? activeTimeout : settleTimeout
        if elapsed >= limit {
            isWheelActive = false
            return false
        }
        return true
    }

    static func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let now = ProcessInfo.processInfo.systemUptime
            ScrollActivity.lastScrollTime = now
            let phaseEnded = event.phase == .ended || event.phase == .cancelled
            let momentumEnded = event.momentumPhase == .ended || event.momentumPhase == .cancelled
            if momentumEnded || (phaseEnded && event.momentumPhase.isEmpty) {
                ScrollActivity.isWheelActive = false
            } else {
                ScrollActivity.isWheelActive = true
            }
            return event
        }
    }
}

private struct ScrollAwareHoverModifier: ViewModifier {
    let action: (Bool) -> Void
    @State private var tracker = HoverTracker()

    @MainActor
    private final class HoverTracker {
        var isInside = false
        var isActive = false
        var pendingActivation: Task<Void, Never>?

        func cancelPending() {
            pendingActivation?.cancel()
            pendingActivation = nil
        }
    }

    init(action: @escaping (Bool) -> Void) {
        self.action = action
        ScrollActivity.installIfNeeded()
    }

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering {
                    tracker.isInside = true
                    if !ScrollActivity.isScrolling {
                        tracker.cancelPending()
                        guard !tracker.isActive else { return }
                        tracker.isActive = true
                        action(true)
                    } else if tracker.pendingActivation == nil, !tracker.isActive {
                        // Cursor entered right as a scroll was settling: wait briefly and
                        // activate once scrolling stops if the pointer is still inside.
                        tracker.pendingActivation = Task { @MainActor in
                            for _ in 0..<6 {
                                do { try await Task.sleep(for: .milliseconds(50)) }
                                catch { return }
                                guard tracker.isInside, !tracker.isActive else {
                                    tracker.pendingActivation = nil
                                    return
                                }
                                if !ScrollActivity.isScrolling {
                                    tracker.pendingActivation = nil
                                    tracker.isActive = true
                                    action(true)
                                    return
                                }
                            }
                            tracker.pendingActivation = nil
                            if tracker.isInside, !tracker.isActive {
                                tracker.isActive = true
                                action(true)
                            }
                        }
                    }
                } else {
                    tracker.isInside = false
                    tracker.cancelPending()
                    guard tracker.isActive else { return }
                    tracker.isActive = false
                    action(false)
                }
            }
            .onDisappear {
                tracker.isInside = false
                tracker.cancelPending()
                if tracker.isActive {
                    tracker.isActive = false
                    action(false)
                }
            }
    }
}
#endif

extension View {
    /// `onHover` that ignores transient pointer entries while content scrolls
    /// quickly beneath a stationary pointer, then activates cleanly as soon as
    /// scrolling settles if the pointer remains over the view.
    func scrollAwareHover(perform action: @escaping (Bool) -> Void) -> some View {
        #if os(macOS)
        modifier(ScrollAwareHoverModifier(action: action))
        #else
        onHover(perform: action)
        #endif
    }
}
