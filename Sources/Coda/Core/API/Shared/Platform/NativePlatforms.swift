import Foundation

/// Registers the three built-in native Swift platforms (QQ Music, Bilibili, YouTube Music).
/// Zero JavaScriptCore, zero WebKit, zero dynamic plugin runtime.
@MainActor
public enum NativePlatforms {
    private static var registered = false

    public static func registerAll() {
        guard !registered else { return }
        registered = true
        PlatformRegistry.register(QQMusicPlatform.shared)
        PlatformRegistry.register(BilibiliPlatform.shared)
        PlatformRegistry.register(YouTubeMusicPlatform.shared)

        #if os(macOS)
        URLCache.shared.memoryCapacity = 4 * 1024 * 1024
        IdleMemoryEviction.install(hiddenDelay: .seconds(15)) {
            QQMusicClient.shared.clearTransientCache()
            BilibiliPlatform.shared.clearTransientCache()
            YouTubeMusicPlatform.shared.clearTransientCache()
            URLCache.shared.removeAllCachedResponses()
        }
        #endif
    }
}
