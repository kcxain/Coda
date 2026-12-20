import Foundation

/// Cross-platform audio source backed directly by a native `MusicPlatform`.
/// Matches recordings via `AudioSourceMatchCache` and resolves streams natively without any JS runtime.
struct NativePlatformAudioSource: AudioSource, Sendable {
    let provider: MusicProvider
    var id: AudioSourceID { AudioSourceID(rawValue: provider.rawValue) }

    func isAvailable() async -> Bool {
        provider.isAvailable
    }

    func isSignedIn() async -> Bool {
        await MainActor.run { provider.platform.hasSession }
    }

    func resolve(_ query: AudioSourceQuery, quality: AudioQuality) async throws -> AudioSourceStream? {
        guard let song = try await match(query) else { return nil }
        guard let playback = await MainActor.run(body: { provider.platform as? any PlatformPlayback }) else {
            return nil
        }
        let requested = ProviderAudioQuality(rawValue: quality.rawValue) ?? .exhigh
        let stream: PlatformStream
        do {
            stream = try await playback.stream(for: song, quality: requested, level: quality.rawValue, single: true)
        } catch {
            throw AudioSourceMiss.noStream(error.localizedDescription)
        }
        guard let raw = stream.url, !raw.isEmpty, let url = URL(string: raw) else { return nil }
        let served = stream.level.flatMap(AudioQuality.init(rawValue:)) ?? quality
        let bitrate = stream.bitrate.flatMap { $0 > 0 ? $0 : nil }
        return AudioSourceStream(
            url: url,
            quality: served,
            bitrate: bitrate,
            title: AudioQualityOption.unifiedTitle(quality: served, bitrate: bitrate.map(Double.init))
        )
    }

    func qualityOptions(_ query: AudioSourceQuery) async throws -> [AudioQualityOption] {
        guard let song = try await match(query) else { return [] }
        let track = try await MainActor.run { try PlatformCatalogStore.shared.register(song) }
        guard let qualities = await MainActor.run(body: { provider.platform as? any PlatformAudioQualities }) else {
            return []
        }
        return try await qualities.qualityOptions(for: song, id: track.id)
    }

    private func match(_ query: AudioSourceQuery) async throws -> ProviderSong? {
        let provider = provider
        return try await AudioSourceMatchCache.shared.song(id, query) {
            guard let searching = await MainActor.run(body: { provider.platform as? any PlatformSearching }) else {
                return []
            }
            let page = try await searching.search(query.keyword, kind: .songs, limit: AudioSourceTrackMatcher.candidateLimit, offset: 0)
            return (page.songs ?? []).compactMap(\.platformSong)
        }
    }
}

/// Explicit proxy routing policy:
/// - QQ Music & Bilibili (domestic China APIs/CDNs) always connect `.direct` (bypassing system proxy).
/// - YouTube Music & Google media always use `.systemProxy` (e.g. macOS HTTP/SOCKS proxy).
enum NetworkProxyPolicy: Sendable {
    case systemProxy
    case direct

    static func policy(for url: URL?) -> NetworkProxyPolicy {
        guard let url, let host = url.host?.lowercased() else { return .systemProxy }
        if host.hasSuffix("qq.com")
            || host.hasSuffix("gtimg.cn")
            || host.hasSuffix("qqmusic.qq.com")
            || host.hasSuffix("weixin.qq.com")
            || host.hasSuffix("bilibili.com")
            || host.hasSuffix("bilivideo.com")
            || host.hasSuffix("bilivideo.cn")
            || host.hasSuffix("bilivideo.net")
            || host.hasSuffix("hdslb.com")
            || host.hasSuffix("biliapi.net")
            || host.hasSuffix("biliapi.com")
            || host.hasSuffix("szbdyd.com")
            || url.path.contains("/upgcxcode/")
        {
            return .direct
        }
        return .systemProxy
    }

    static func apply(_ policy: NetworkProxyPolicy, to config: URLSessionConfiguration) {
        if policy == .direct {
            config.connectionProxyDictionary = [:]
        }
    }
}

/// Shared ephemeral URLSession factory for native platform clients:
/// zero URLCache memory overhead, strict cookie isolation, explicit proxy policy.
enum NativePlatformHTTP {
    /// Shared direct-connect session for large media downloads/prefetch (QQ/Bilibili) with no URLCache.
    static let directDownloadSession: URLSession = makeEphemeralSession(
        requestTimeout: 30,
        resourceTimeout: 600,
        proxyPolicy: .direct
    )

    static func makeEphemeralSession(
        requestTimeout: TimeInterval = 15,
        resourceTimeout: TimeInterval = 30,
        proxyPolicy: NetworkProxyPolicy = .systemProxy,
        delegate: (any URLSessionDelegate)? = nil
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        NetworkProxyPolicy.apply(proxyPolicy, to: config)
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
}

/// Shared `PlatformSongCatalog` reference & credit mapping for platforms that store
/// artist/album metadata in `PlatformTrackReference.plugin(_:_:)` (`_artists`, `_album`).
@MainActor
enum PluginDataSongCatalog {
    static func registerReferences(
        of song: ProviderSong,
        provider: MusicProvider,
        artistsKey: String = "_artists",
        albumKey: String = "_album"
    ) {
        guard let data = song.reference.pluginData else { return }
        let store = PlatformCatalogStore.shared
        for artist in data[artistsKey]?.array ?? [] {
            guard let id = artist["id"]?.string, !id.isEmpty else { continue }
            let key = PlatformCatalogStore.identifier(provider: provider, kind: "artist", value: id)
            if store.catalog.artists[key] == nil {
                store.catalog.artists[key] = ProviderArtist(
                    id: id,
                    name: artist["name"]?.string ?? "",
                    coverURL: nil,
                    source: provider
                )
            }
        }
        if let album = data[albumKey], let id = album["id"]?.string, !id.isEmpty {
            let key = PlatformCatalogStore.identifier(provider: provider, kind: "album", value: id)
            if store.catalog.albums[key] == nil {
                store.catalog.albums[key] = ProviderAlbum(
                    id: id,
                    name: album["name"]?.string ?? song.album,
                    artistName: song.artists,
                    coverURL: song.coverURL,
                    source: provider,
                    trackCount: nil
                )
            }
        }
    }

    static func credits(
        of song: ProviderSong,
        provider: MusicProvider,
        names: (artists: [ArtistRef], album: AlbumRef),
        artistsKey: String = "_artists",
        albumKey: String = "_album"
    ) -> (artists: [ArtistRef], album: AlbumRef) {
        guard let data = song.reference.pluginData else { return names }
        var (artists, album) = names
        let credited = (data[artistsKey]?.array ?? []).compactMap { artist -> ArtistRef? in
            guard let name = artist["name"]?.string, !name.isEmpty else { return nil }
            let id = artist["id"]?.string.flatMap {
                $0.isEmpty ? nil : PlatformCatalogStore.identifier(provider: provider, kind: "artist", value: $0)
            } ?? 0
            return ArtistRef(id: id, name: name)
        }
        if !credited.isEmpty { artists = credited }
        if let albumID = data[albumKey]?["id"]?.string, !albumID.isEmpty {
            let key = PlatformCatalogStore.identifier(provider: provider, kind: "album", value: albumID)
            let albumName = data[albumKey]?["name"]?.string ?? song.album
            album = AlbumRef(id: key, name: albumName, picUrl: album.picUrl)
        }
        return (artists, album)
    }
}
