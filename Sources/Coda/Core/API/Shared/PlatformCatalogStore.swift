import CryptoKit
import Foundation

/// Converts vendor models at the API boundary. Stable negative IDs keep all
/// existing queues, caches and offline files separate from NetEase's IDs.
@MainActor
final class PlatformCatalogStore {
    static let shared = PlatformCatalogStore()
    struct Catalog: Codable, Sendable {
        var songs: [Int: ProviderSong] = [:]
        var playlists: [Int: ProviderPlaylist] = [:]
        var artists: [Int: ProviderArtist] = [:]
        var albums: [Int: ProviderAlbum] = [:]
        var charts: Set<Int> = []
        var pendingCreated: [Int: ProviderPlaylist]? = nil
        var pendingDeleted: [String: Set<Int>]? = nil
        /// First-song cover of each platform's 「我喜欢」, keyed by playlist ID.
        var likedCovers: [Int: String]? = nil
    }
    nonisolated private static let maxEphemeralSongs = 5_000
    private let url = CodaPaths.applicationSupport.appendingPathComponent("platform-catalog.json")
    private var loadedCatalog: Catalog?
    private var catalogLoad: Task<Catalog, Never>?
    private let catalogWriter = DispatchQueue(label: "wow.caicai.coda.platform-catalog", qos: .utility)
    private var saveTask: Task<Void, Never>?
    private var saveAfter: ContinuousClock.Instant = .now
    private var isWriting = false
    private var needsWriteAgain = false
    private var touchCounter: UInt64 = 0
    private var songTouchOrder: [Int: UInt64] = [:]
    private var pinnedSongIDs: Set<Int> = []
    private init() {}

    private func touchSong(_ id: Int, pin: Bool = false) {
        touchCounter &+= 1
        songTouchOrder[id] = touchCounter
        if pin { pinnedSongIDs.insert(id) }
    }

    nonisolated static func trim(
        _ catalog: inout Catalog,
        pinnedSongIDs: Set<Int>,
        touchOrder: [Int: UInt64],
        maxEphemeralSongs: Int = maxEphemeralSongs
    ) {
        guard catalog.songs.count > maxEphemeralSongs else { return }
        let unpinned = catalog.songs.keys.filter { !pinnedSongIDs.contains($0) }
        guard unpinned.count > maxEphemeralSongs else { return }
        let excess = unpinned.count - maxEphemeralSongs
        let victims = unpinned.sorted { lhs, rhs in
            let lt = touchOrder[lhs] ?? 0
            let rt = touchOrder[rhs] ?? 0
            return lt != rt ? lt < rt : lhs < rhs
        }.prefix(excess)
        for id in victims {
            catalog.songs.removeValue(forKey: id)
        }
    }

    private nonisolated static func readCatalog(at url: URL) -> Catalog {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Catalog.self, from: data) else { return Catalog() }
        return saved
    }

    func prepareCatalog() async {
        guard loadedCatalog == nil else { return }
        // Plugin results wait for this before registering, so it gates the
        // first page's content: load at the priority of the UI waiting on it.
        let load = catalogLoad ?? Task.detached(priority: .userInitiated) { [url] in Self.readCatalog(at: url) }
        catalogLoad = load
        let saved = await load.value
        // Synchronous playback restoration may already have loaded and updated it.
        if loadedCatalog == nil { loadedCatalog = saved }
        catalogLoad = nil
    }

    /// The platform adapters read and update it directly.
    var catalog: Catalog {
        get {
            if loadedCatalog == nil { loadedCatalog = Self.readCatalog(at: url) }
            return loadedCatalog!
        }
        _modify {
            if loadedCatalog == nil { loadedCatalog = Self.readCatalog(at: url) }
            yield &loadedCatalog!
        }
    }
    nonisolated static func identifier(provider: MusicProvider, kind: String, value: String) -> Int {
        // NetEase items kept their own positive numeric IDs before plugins, and
        // saved data (likes, history, downloads, pins) still refers to them.
        if provider == .netease, let number = Int(value), number > 0 { return number }
        var hasher = SHA256()
        let colon: UInt8 = 0x3A
        func feed(_ string: String) {
            var copy = string
            copy.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        }
        feed(provider.rawValue)
        withUnsafeBytes(of: colon) { hasher.update(bufferPointer: $0) }
        feed(kind)
        withUnsafeBytes(of: colon) { hasher.update(bufferPointer: $0) }
        feed(value)
        let digest = hasher.finalize()
        let number = digest.prefix(7).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return -Int(number + 1)
    }
    var provider: MusicProvider { MusicProviderContext.shared.current }
    private func source(_ source: ProviderSongSource) -> MusicProvider { MusicProvider(rawValue: source.rawValue) ?? .netease }
    /// The platform that issued an ID. NetEase IDs are positive; the others are hashed
    /// to negative IDs and recorded in the catalog.
    func provider(ofID id: Int) -> MusicProvider? {
        if id > 0 { return .netease }
        guard id < 0 else { return nil }
        let origin = catalog.songs[id]?.source ?? catalog.playlists[id]?.source
            ?? catalog.albums[id]?.source ?? catalog.artists[id]?.source
        return origin.map(source)
    }
    /// Stores `value` under `id`; true when that changed the catalog. The
    /// catalog is written whole (tens of MB on a phone), so registering
    /// what it already holds must not rewrite it.
    @discardableResult
    private func put<Value: Equatable>(_ value: Value, _ keyPath: WritableKeyPath<Catalog, [Int: Value]>,
                                       _ id: Int) -> Bool {
        guard catalog[keyPath: keyPath][id] != value else { return false }
        catalog[keyPath: keyPath][id] = value
        return true
    }

    func persist() {
        // Coalesce bursts of catalog registrations (e.g. library/home refreshes) so
        // capturing a snapshot of a multi-MB catalog doesn't trigger main-thread CoW
        // clones while a previous write is still encoding JSON in the background.
        saveAfter = .now + .seconds(4)
        if isWriting {
            needsWriteAgain = true
            return
        }
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                do { try await Task.sleep(until: self.saveAfter, clock: .continuous) }
                catch { self.saveTask = nil; return }
            } while ContinuousClock.now < self.saveAfter
            self.saveTask = nil
            self.flushWrite()
        }
    }

    private func flushWrite() {
        guard !isWriting else {
            needsWriteAgain = true
            return
        }
        guard loadedCatalog != nil else { return }
        if loadedCatalog!.songs.count > Self.maxEphemeralSongs {
            Self.trim(&loadedCatalog!, pinnedSongIDs: pinnedSongIDs, touchOrder: songTouchOrder)
            if songTouchOrder.count > loadedCatalog!.songs.count + 512 {
                songTouchOrder = songTouchOrder.filter { loadedCatalog!.songs[$0.key] != nil }
            }
        }
        guard let snapshot = loadedCatalog else { return }
        isWriting = true
        needsWriteAgain = false
        let url = self.url
        catalogWriter.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            } catch { /* Metadata can be rehydrated from a Track or the next service response. */ }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWriting = false
                if self.needsWriteAgain {
                    self.needsWriteAgain = false
                    self.persist()
                }
            }
        }
    }
    static func decode<T: Decodable>(_ type: T.Type = T.self, _ object: [String: Any]) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
    }

    private enum LegacyPluginKeys {
        static let artists = "_artists"
        static let album = "_album"
        static let liked = "_liked"
        static let playCount = "_playCount"
        static let copywriter = "_copywriter"
        static let creatorName = "_creatorName"
        static let creatorAvatar = "_creatorAvatar"
        static let kind = "_kind"
    }

    private func registerOne(_ song: ProviderSong, shouldPersist: Bool) -> (track: Track, changed: Bool) {
        let provider = source(song.source)
        let value = song.platformHandle
        let cloud = song.kugou?.cloud
        let isCloud = cloud != nil || song.reference.pluginData?[LegacyPluginKeys.kind]?.string == "cloud"
        let id = Self.identifier(provider: provider, kind: isCloud ? "cloud" : "song", value: cloud.map { "\($0.ownerID):\($0.fileID):\(value)" } ?? value)
        let names = (artists: [ArtistRef(id: 0, name: song.artists)],
                     album: AlbumRef(id: 0, name: song.album, picUrl: song.coverURL?.absoluteString ?? ""))
        var changed = false
        let artistCountBefore = catalog.artists.count
        let albumCountBefore = catalog.albums.count
        let mapping = provider.platform as? any PlatformSongCatalog
        mapping?.registerReferences(of: song)
        if catalog.artists.count != artistCountBefore || catalog.albums.count != albumCountBefore {
            changed = true
        }
        let credits = mapping?.credits(of: song, names: names) ?? Self.defaultCredits(of: song, names: names)
        if put(Self.preferredPlaybackMetadata(cached: catalog.songs[id], incoming: song), \.songs, id) {
            changed = true
        }
        touchSong(id)
        if shouldPersist && changed { persist() }
        return (Track(id: id, song: song, artists: credits.artists, album: credits.album), changed)
    }

    func register(_ song: ProviderSong) throws -> Track {
        registerOne(song, shouldPersist: true).track
    }

    private static func defaultCredits(of song: ProviderSong, names: (artists: [ArtistRef], album: AlbumRef)) -> (artists: [ArtistRef], album: AlbumRef) {
        let provider = song.source
        switch song.reference {
        case .kugou:
            return Track.legacyKugouCredits(of: song)
        case .qq(let ref):
            let artists = (ref.artists ?? []).isEmpty ? names.artists : (ref.artists ?? []).map {
                ArtistRef(id: $0.id.isEmpty ? 0 : Self.identifier(provider: provider, kind: "artist", value: $0.id), name: $0.name)
            }
            let album = ref.albumMID.flatMap { $0.isEmpty ? nil : $0 }.map {
                AlbumRef(id: Self.identifier(provider: provider, kind: "album", value: $0), name: song.album, picUrl: names.album.picUrl)
            } ?? names.album
            return (artists, album)
        case .qishui(let ref):
            let artists = (ref?.artists ?? []).isEmpty ? names.artists : (ref?.artists ?? []).map {
                ArtistRef(id: $0.id.isEmpty ? 0 : Self.identifier(provider: provider, kind: "artist", value: $0.id), name: $0.name)
            }
            let album = ref?.albumID.flatMap { $0.isEmpty ? nil : $0 }.map {
                AlbumRef(id: Self.identifier(provider: provider, kind: "album", value: $0), name: song.album, picUrl: names.album.picUrl)
            } ?? names.album
            return (artists, album)
        case .bodian(let ref):
            let artists = (ref?.artists ?? []).isEmpty ? names.artists : (ref?.artists ?? []).map {
                ArtistRef(id: $0.id.isEmpty ? 0 : Self.identifier(provider: provider, kind: "artist", value: $0.id), name: $0.name)
            }
            let album = ref?.albumID.flatMap { $0.isEmpty ? nil : $0 }.map {
                AlbumRef(id: Self.identifier(provider: provider, kind: "album", value: $0), name: song.album, picUrl: names.album.picUrl)
            } ?? names.album
            return (artists, album)
        case .netease, .plugin:
            var (artists, album) = names
            let data = song.reference.pluginData ?? [:]
            let credited = (data[LegacyPluginKeys.artists]?.array ?? []).compactMap { artist -> ArtistRef? in
                guard let name = artist["name"]?.string else { return nil }
                let id = artist["id"]?.string.map { Self.identifier(provider: provider, kind: "artist", value: $0) } ?? 0
                return ArtistRef(id: id, name: name)
            }
            if !credited.isEmpty { artists = credited }
            if let id = data[LegacyPluginKeys.album]?["id"]?.string {
                album = AlbumRef(id: Self.identifier(provider: provider, kind: "album", value: id), name: song.album, picUrl: album.picUrl)
            }
            return (artists, album)
        }
    }

    /// Puts a saved track's song back in the catalog.
    func restore(_ track: Track) {
        guard let song = track.platformSong else { return }
        (source(song.source).platform as? any PlatformSongCatalog)?.registerReferences(of: song)
        put(Self.preferredPlaybackMetadata(cached: catalog.songs[track.id], incoming: song), \.songs, track.id)
        touchSong(track.id, pin: true)
    }

    static func preferredPlaybackMetadata(cached: ProviderSong?, incoming: ProviderSong) -> ProviderSong {
        guard let cached, incoming.source == .kugou, cached.source == incoming.source,
              cached.kugou?.cloud == incoming.kugou?.cloud,
              cached.kugou?.hash?.lowercased() == incoming.kugou?.hash?.lowercased(),
              cached.kugou?.hash?.isEmpty == false,
              cached.name == incoming.name, cached.artists == incoming.artists,
              cached.kugou?.albumID == incoming.kugou?.albumID else { return incoming }
        let cachedCount = kugouMetadataQualityCount(cached)
        let incomingCount = kugouMetadataQualityCount(incoming)
        return cachedCount > incomingCount ? cached : incoming
    }

    private static func kugouMetadataQualityCount(_ song: ProviderSong) -> Int {
        let hashes = song.kugou?.qualityHashes ?? [:]
        var seen = Set<String>()
        for quality in [ProviderAudioQuality.standard, .exhigh, .lossless, .hires] {
            let hash = (hashes[quality.rawValue] ?? (quality == .standard ? song.kugou?.hash : nil) ?? "").uppercased()
            if !hash.isEmpty { seen.insert(hash) }
        }
        return seen.count
    }

    func song(_ id: Int) throws -> ProviderSong {
        if let song = catalog.songs[id], source(song.source) == provider {
            touchSong(id)
            return song
        }
        // A NetEase song saved before plugins is known by its ID alone.
        guard id > 0, provider == .netease else { throw MusicProviderError.missingTrack }
        return ProviderSong(id: id, name: "", artists: "", album: "", coverURL: nil, duration: 0, reference: .netease)
    }
    /// The song a track stands for. NetEase tracks saved before plugins carry
    /// none: the catalog's, else one known by its ID alone.
    func song(of track: Track) -> ProviderSong? {
        if let song = track.platformSong { return song }
        guard track.provider == .netease, track.id > 0 else { return nil }
        if let song = catalog.songs[track.id], song.source == .netease { return song }
        return ProviderSong(id: track.id, name: track.name, artists: track.artistNames, album: track.album.name ?? "",
                            coverURL: track.album.picUrl.flatMap { URL(string: $0) }, duration: track.duration, reference: .netease, fee: track.fee)
    }
    func tracks(_ songs: [ProviderSong]) throws -> [Track] {
        var anyChanged = false
        var result: [Track] = []
        result.reserveCapacity(songs.count)
        for song in songs {
            let (track, changed) = registerOne(song, shouldPersist: false)
            if changed { anyChanged = true }
            result.append(track)
        }
        if anyChanged { persist() }
        return result
    }
    func playlist(_ item: ProviderPlaylist, owned: Bool = false, liked: Bool = false, chart: Bool = false) throws -> PlaylistSummary {
        let pluginKind = item.reference.pluginData?[LegacyPluginKeys.kind]?.string
        let kind = item.qishui?.radio != nil || item.qq?.isRadio == true || pluginKind == "radio" ? "radio"
            : (chart || pluginKind == "chart" ? "chart" : "playlist")
        let value = item.bodian?.playlistID ?? item.qishui?.playlistID
            ?? item.reference.pluginData?[PluginData.handleKey]?.string ?? String(item.id)
        let id = Self.identifier(provider: source(item.source), kind: kind, value: value)
        var metadata = item
        // The catalog is shared across accounts. Subscription state belongs to
        // the active library and must never be restored from this metadata.
        if item.source == .qishui || item.source == .bodian { metadata.isSubscribed = nil }
        var changed = put(metadata, \.playlists, id)
        if chart, !catalog.charts.contains(id) {
            catalog.charts.insert(id)
            changed = true
        }
        if changed { persist() }
        let pluginData = item.reference.pluginData
        let playCount = pluginData?[LegacyPluginKeys.playCount]?.int.flatMap { $0 > 0 ? $0 : nil } ?? 0
        let copywriter = pluginData?[LegacyPluginKeys.copywriter]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let creatorName = pluginData?[LegacyPluginKeys.creatorName]?.string ?? item.creatorName
        let creatorAvatar = pluginData?[LegacyPluginKeys.creatorAvatar]?.string
        let creator: PlaylistCreator?
        if item.isOwned ?? owned, let profile = Self.account(on: source(item.source)) {
            creator = PlaylistCreator(userId: profile.userId, nickname: profile.nickname,
                                      avatarUrl: profile.avatarUrl.flatMap { $0.isEmpty ? nil : $0 } ?? creatorAvatar)
        } else if !creatorName.isEmpty {
            creator = PlaylistCreator(userId: item.ownerID.flatMap(Int.init) ?? 0, nickname: creatorName, avatarUrl: creatorAvatar)
        } else {
            creator = nil
        }
        return PlaylistSummary(
            id: id,
            name: item.name,
            coverURL: likedCover(for: id) ?? item.coverURL?.absoluteString,
            playCount: playCount,
            trackCount: item.trackCount,
            copywriter: copywriter,
            creator: creator,
            specialType: liked ? 5 : 0,
            subscribed: item.isSubscribed ?? false
        )
    }

    /// The account in use on `provider`. `AccountStore` holds only the base
    /// platform's, and other platforms' lists are read beside it.
    static func account(on provider: MusicProvider) -> UserProfile? {
        if provider == AccountStore.shared.provider, let profile = AccountStore.shared.profile { return profile }
        return provider.platform.cachedAccount()
    }

    // Catalog reads: each platform's adapter fetches; the catalog maps and registers.

    func recommendedPlaylists(limit: Int = 30) async throws -> [PlaylistSummary] {
        let ticket = MusicProviderContext.shared.ticket
        let items = try await MusicLibrary.capability((any PlatformRecommendedPlaylists).self).recommendedPlaylists(limit: limit)
        try MusicProviderContext.shared.check(ticket)
        return try items.map { try playlist($0) }
    }

    func topLists() async throws -> [ToplistItem] {
        guard provider.supports(.toplists) else { throw MusicProviderError.unsupported }
        let ticket = MusicProviderContext.shared.ticket
        let items = try await MusicLibrary.capability((any PlatformToplists).self).toplists()
        await prepareCatalog()
        try MusicProviderContext.shared.check(ticket)
        return try items.map { item in
            let mapped = try playlist(item, chart: true)
            return ToplistItem(id: mapped.id, name: mapped.name, coverImgUrl: mapped.coverURL ?? "")
        }
    }

    func toplistPreviewTracks(id: Int) async throws -> ToplistPreview {
        if let preview = try await (MusicLibrary.current as? any PlatformToplists)?.toplistPreview(id: id) { return preview }
        return (Array(try await playlistDetail(id: id).playlist.tracks.prefix(10)), [:], [:])
    }

    func playlistDetail(id: Int) async throws -> PlaylistDetailPage {
        let ticket = MusicProviderContext.shared.ticket
        await prepareCatalog()
        try MusicProviderContext.shared.check(ticket)
        let item = try catalogPlaylist(id)
        let content = try await MusicLibrary.capability((any PlatformPlaylistReading).self).loadPlaylist(item, id: id)
        try MusicProviderContext.shared.check(ticket)
        let mapped = try tracks(content.songs)
        if isFavoritesPlaylist(content.playlist), !content.isChart { rememberLikedCover(id: id, firstTrack: mapped.first) }
        var detail = PlaylistDetail(summary: try playlist(content.playlist, owned: content.isOwned, liked: content.isLiked, chart: content.isChart))
        detail.qishuiFeed = content.qishuiFeed
        if let description = content.description, !description.isEmpty { detail.description = description }
        detail.tracks = mapped
        detail.trackIds = mapped.map { TrackIDRef(id: $0.id) }
        detail.trackCount = mapped.count
        return .init(playlist: detail, privileges: nil)
    }

    func recommendations(fm: Bool = false) async throws -> [Track] {
        guard provider.supports(fm ? .personalFM : .recommendedSongs) else { throw MusicProviderError.unsupported }
        if fm { return try await MusicLibrary.capability((any PlatformPersonalFM).self).personalFM() }
        return try await MusicLibrary.capability((any PlatformRecommendedSongs).self).recommendedSongs()
    }

    func artistAlbums(id: Int, limit: Int, offset: Int) async throws -> ArtistAlbumsPage {
        guard provider.supports(.artistAlbums) else { throw MusicProviderError.unsupported }
        let artist = try catalogArtist(id, on: provider)
        let ticket = MusicProviderContext.shared.ticket
        let page = try await MusicLibrary.capability((any PlatformArtistAlbums).self).artistAlbums(artist, limit: limit, offset: offset)
        try MusicProviderContext.shared.check(ticket)
        var changed = false
        let albums = page.albums.map { item in
            let key = Self.identifier(provider: provider, kind: "album", value: item.id)
            if put(item, \.albums, key) { changed = true }
            return AlbumSummary(
                id: key,
                name: item.name,
                picUrl: item.coverURL?.absoluteString ?? "",
                artistName: item.artistName,
                publishTime: item.releaseDateMS ?? 0,
                size: item.trackCount ?? 0,
                subType: item.releaseType ?? ""
            )
        }
        if changed { persist() }
        return .init(hotAlbums: albums, more: page.hasMore)
    }

    func lyric(id: Int) async throws -> LyricResponse {
        let ticket = MusicProviderContext.shared.ticket
        let item = try song(id)
        let response = try await MusicLibrary.capability((any PlatformLyrics).self).lyric(for: item)
        try MusicProviderContext.shared.check(ticket)
        return response
    }

    func comments(id: Int, sort: SongCommentSort, offset: Int, before: Double = 0, limit: Int) async throws -> SongCommentsPage {
        let ticket = MusicProviderContext.shared.ticket
        let item = try song(id)
        let page = try await MusicLibrary.capability((any PlatformComments).self).comments(for: item, sort: sort, offset: offset, before: before, limit: limit)
        try MusicProviderContext.shared.check(ticket)
        return page
    }

    /// The catalog entry behind a Coda album ID on `provider`.
    /// The playlist for `id`; a NetEase one saved before plugins is known by its ID alone.
    func catalogPlaylist(_ id: Int) throws -> ProviderPlaylist {
        if let item = catalog.playlists[id], source(item.source) == provider { return item }
        guard id > 0, provider == .netease else { throw MusicProviderError.missingTrack }
        return ProviderPlaylist(id: id, name: "", coverURL: nil)
    }

    func catalogAlbum(_ id: Int, on provider: MusicProvider) throws -> ProviderAlbum {
        if let item = catalog.albums[id], source(item.source) == provider { return item }
        guard id > 0, provider == .netease else { throw MusicProviderError.missingTrack }
        return ProviderAlbum(id: String(id), name: "", artistName: "", coverURL: nil, source: .netease)
    }

    func catalogArtist(_ id: Int, on provider: MusicProvider) throws -> ProviderArtist {
        if let item = catalog.artists[id], source(item.source) == provider { return item }
        guard id > 0, provider == .netease else { throw MusicProviderError.missingTrack }
        return ProviderArtist(id: String(id), name: "", coverURL: nil, source: .netease)
    }

    /// One page of comments; platforms without hot comments repeat the page as hot.
    static func commentsPage(_ comments: [ProviderSongComment], total: Int, offset: Int) -> SongCommentsPage {
        let mapped = comments.map { comment in
            SongComment(
                commentId: comment.id,
                user: SongComment.Author(
                    userId: 0,
                    nickname: comment.nickname,
                    avatarUrl: comment.avatarURL?.absoluteString ?? ""
                ),
                content: comment.content,
                time: comment.time.timeIntervalSince1970 * 1000,
                likedCount: comment.likedCount
            )
        }
        let hasMore = !mapped.isEmpty && offset + mapped.count < total
        return SongCommentsPage(comments: mapped, hotComments: mapped, total: total, more: hasMore, hasMore: hasMore)
    }

    // Library and search reads: each platform's adapter serves them.

    func userPlaylists() async throws -> [PlaylistSummary] {
        try await MusicLibrary.capability((any PlatformLibrary).self).userPlaylists()
    }

    /// Albums found by keyword; unlike catalog albums they carry the release type.
    func registerSearchAlbums(_ items: [ProviderAlbum], provider: MusicProvider) throws -> [AlbumSummary] {
        var changed = false
        let result = items.map { item in
            let id = Self.identifier(provider: provider, kind: "album", value: item.id)
            if put(item, \.albums, id) { changed = true }
            return AlbumSummary(
                id: id,
                name: item.name,
                picUrl: item.coverURL?.absoluteString ?? "",
                artistName: item.artistName,
                size: item.trackCount ?? 0,
                subType: item.releaseType ?? ""
            )
        }
        if changed { persist() }
        return result
    }

    func registerSearchArtists(_ items: [ProviderArtist], provider: MusicProvider) throws -> [ArtistSummary] {
        try registerProviderArtists(items, provider: provider)
    }

    /// The account's followed artists, marked followed.
    func registerFollowedArtists(_ items: [ProviderArtist], provider: MusicProvider) throws -> [ArtistSummary] {
        var changed = false
        let result = items.map { item in
            let id = Self.identifier(provider: provider, kind: "artist", value: item.id)
            if put(item, \.artists, id) { changed = true }
            return ArtistSummary(id: id, name: item.name, picUrl: item.coverURL?.absoluteString ?? "", followed: true)
        }
        if changed { persist() }
        return result
    }

    /// NetEase draws 「我喜欢」 as its first song's cover with a heart; the
    /// other platforms get the same artwork, composed by `ImageCache`.
    private func likedCover(for id: Int) -> String? {
        guard let cover = catalog.likedCovers?[id], let url = URL(string: cover) else { return nil }
        return url.markedAsLikedPlaylistCover.absoluteString
    }

    func rememberLikedCover(id: Int, firstTrack: Track?) {
        let cover = PlaylistCoverSource.firstValid([firstTrack?.album.picUrl])
        guard catalog.likedCovers?[id] != cover else { return }
        var covers = catalog.likedCovers ?? [:]
        covers[id] = cover
        catalog.likedCovers = covers.isEmpty ? nil : covers
        persist()
    }

    /// Library lists are fetched before the liked songs; refresh their cover afterwards.
    func applyingLikedCover(_ playlist: PlaylistSummary) -> PlaylistSummary {
        guard playlist.id < 0, let cover = likedCover(for: playlist.id), cover != playlist.coverURL else { return playlist }
        var updated = playlist
        updated.coverURL = cover
        return updated
    }

    func isFavoritesPlaylist(_ item: ProviderPlaylist) -> Bool {
        if let data = item.reference.pluginData { return data[LegacyPluginKeys.liked]?.bool == true }
        if item.source == .qishui { return item.qishui?.type == 1 }
        if item.source == .qq { return item.id == -201 }
        return ["我喜欢", "我的喜欢", "我喜欢的音乐", "喜欢的音乐"].contains(item.name)
    }

    func restoredPlaySource(_ source: PlaySource) -> PlaySource {
        source
    }

    func registerProviderAlbums(_ items: [ProviderAlbum], provider: MusicProvider) throws -> [AlbumSummary] {
        var changed = false
        let result = items.map { item in
            let id = Self.identifier(provider: provider, kind: "album", value: item.id)
            if put(item, \.albums, id) { changed = true }
            return AlbumSummary(
                id: id,
                name: item.name,
                picUrl: item.coverURL?.absoluteString ?? "",
                artistName: item.artistName,
                publishTime: item.releaseDateMS ?? 0,
                size: item.trackCount ?? 0
            )
        }
        if changed { persist() }
        return result
    }

    func registerProviderArtists(_ items: [ProviderArtist], provider: MusicProvider) throws -> [ArtistSummary] {
        var changed = false
        let result = items.map { item in
            let id = Self.identifier(provider: provider, kind: "artist", value: item.id)
            if put(item, \.artists, id) { changed = true }
            return ArtistSummary(id: id, name: item.name, picUrl: item.coverURL?.absoluteString ?? "")
        }
        if changed { persist() }
        return result
    }

    func like(id: Int, liked: Bool) async throws {
        guard provider.supportsFavoriteChanges else { throw MusicProviderError.unsupported }
        let item = try song(id)
        let ticket = MusicProviderContext.shared.ticket
        try await MusicLibrary.capability((any PlatformFavorites).self).setLiked(item, liked: liked)
        try MusicProviderContext.shared.check(ticket)
    }

    // Playback: each platform resolves its own streams.

    func songAudioQualityOptions(id: Int) async throws -> [AudioQualityOption] {
        let item = try song(id)
        guard let qualities = source(item.source).platform as? any PlatformAudioQualities else { return [] }
        let ticket = MusicProviderContext.shared.ticket
        let options = try await qualities.qualityOptions(for: item, id: id)
        try MusicProviderContext.shared.check(ticket)
        return options
    }

    func songAudioQualities(id: Int) async throws -> [AudioQuality] {
        let item = try song(id)
        guard let qualities = source(item.source).platform as? any PlatformAudioQualities else { return [] }
        return try await qualities.knownQualities(for: item, id: id)
    }

    private static func songURLData(id: Int, item: ProviderSong, stream: PlatformStream) -> SongURLData {
        SongURLData(
            id: id,
            url: stream.url,
            br: stream.bitrate ?? 0,
            size: stream.size ?? 0,
            type: stream.format,
            level: stream.level,
            time: stream.durationMS ?? Int(item.duration * 1000),
            code: stream.url == nil ? 404 : 200
        )
    }

    func songURLs(ids: [Int], level: String) async throws -> [SongURLData] {
        guard !ids.isEmpty else { return [] }
        let ticket = MusicProviderContext.shared.ticket
        let playback = try MusicLibrary.capability((any PlatformPlayback).self)
        let quality = ProviderAudioQuality(rawValue: level) ?? .hires
        let items = try ids.map { id -> (id: Int, song: ProviderSong) in
            let item = try song(id)
            touchSong(id, pin: true)
            return (id, item)
        }
        if items.count == 1, let only = items.first {
            let stream = try await playback.stream(for: only.song, quality: quality, level: level, single: true)
            try MusicProviderContext.shared.check(ticket)
            return [Self.songURLData(id: only.id, item: only.song, stream: stream)]
        }
        let resolved = try await withThrowingTaskGroup(of: (Int, SongURLData).self) { group in
            for (index, entry) in items.enumerated() {
                group.addTask { @MainActor in
                    let stream = try await playback.stream(for: entry.song, quality: quality, level: level, single: false)
                    return (index, Self.songURLData(id: entry.id, item: entry.song, stream: stream))
                }
            }
            var pairs: [(Int, SongURLData)] = []
            pairs.reserveCapacity(items.count)
            for try await pair in group {
                pairs.append(pair)
            }
            return pairs.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try MusicProviderContext.shared.check(ticket)
        return resolved
    }

}

extension PlatformCatalogStore {
    func renamePlaylist(id: Int, name: String) async throws -> String {
        guard provider.descriptor.renamesPlaylists else { throw MusicProviderError.unsupported }
        return try await MusicLibrary.capability((any PlatformPlaylistEditing).self).renamePlaylist(id: id, name: name)
    }
}

