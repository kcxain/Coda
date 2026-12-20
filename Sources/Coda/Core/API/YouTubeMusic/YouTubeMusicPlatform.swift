import Foundation
import Security

/// 100% pure-native Swift YouTube Music platform.
/// ZERO JavaScriptCore, ZERO WebKit: powered by URLSession + CryptoKit + deterministic Swift cipher.
@MainActor
final class YouTubeMusicPlatform: MusicPlatform,
    PlatformSongCatalog,
    PlatformSearching,
    PlatformSearchKeywords,
    PlatformPlayback,
    PlatformAudioQualities,
    PlatformLibrary,
    PlatformLikedSongs,
    PlatformRecentPlays,
    PlatformPlaylistReading,
    PlatformPlaylistEditing,
    PlatformFavorites,
    PlatformPlaylistSubscriptions,
    PlatformAlbumCollection,
    PlatformArtistFollowing,
    PlatformAlbumReading,
    PlatformArtistReading,
    PlatformArtistTracks,
    PlatformArtistAlbums,
    PlatformSimilarArtists,
    PlatformSimilarSongs,
    PlatformToplists,
    PlatformRecommendedPlaylists,
    PlatformRecommendedSongs,
    PlatformPersonalFM,
    PlatformIntelligenceMode,
    PlatformHomeFeed,
    PlatformExplore,
    PlatformNewAlbums,
    PlatformTopArtists,
    PlatformCategoryPlaylists,
    PlatformLyrics,
    PlatformComments
{
    static let shared = YouTubeMusicPlatform()

    private static let sessionKey = "youtube-music.session.v1"
    private static let profileKey = "youtube-music.profile.v1"
    private static let videoPrefixRegex = try! NSRegularExpression(pattern: #"^(?:video|mv|视频|影片)[:：]\s*"#, options: .caseInsensitive)

    private nonisolated static let glyphPath =
        "12 1 m 18.08 1 23 5.92 23 12 c 23 18.08 18.08 23 12 23 c 5.92 23 1 18.08 1 12 c 1 5.92 5.92 1 12 1 c h " +
        "12 3.5 m 7.31 3.5 3.5 7.31 3.5 12 c 3.5 16.69 7.31 20.5 12 20.5 c 16.69 20.5 20.5 16.69 20.5 12 c " +
        "20.5 7.31 16.69 3.5 12 3.5 c h 9.5 7 m 17 12 l 9.5 17 l h"

    nonisolated let descriptor: PlatformDescriptor

    private let sessionStore = YouTubeMusicSessionStore()
    private let client: YouTubeMusicClient
    private var cachedProfile: PlatformProfile?
    private var cachedExploreShelves: [ExploreShelf] = [.recommended]
    private var exploreCategoryEndpoints: [String: (browseID: String, params: String?)] = [:]

    private var currentSession: YouTubeMusicSession? { sessionStore.session }

    private init() {
        let sessionStore = self.sessionStore
        self.client = YouTubeMusicClient(sessionStore: sessionStore)
        self.descriptor = PlatformDescriptor(
            provider: .youtubeMusic,
            name: "YouTube Music",
            shortName: "YTM",
            palette: [0xFF0033, 0xFF3355, 0xC90026, 0xFF8094],
            glyph: YouTubeMusicPlatform.glyphPath,
            endpoints: [
                .login: .init("cookie"),
                .profile: .init("account/account_menu"),
                .songDetails: .init("music/get_queue"),
                .searchSongs: .init("search"),
                .searchArtists: .init("search"),
                .searchAlbums: .init("search"),
                .searchPlaylists: .init("search"),
                .searchSuggestions: .init("music/get_search_suggestions"),
                .playback: .init("player"),
                .audioQualities: .init("player"),
                .userPlaylists: .init("browse/FEmusic_liked_playlists"),
                .likedSongs: .init("browse/VLLM"),
                .recentPlays: .init("browse/FEmusic_history"),
                .playlistDetail: .init("browse/VL"),
                .playlistCreation: .init("playlist/create"),
                .playlistDeletion: .init("playlist/delete"),
                .playlistTrackAddition: .init("browse/edit_playlist"),
                .playlistChanges: .init("browse/edit_playlist"),
                .favoriteChanges: .init("like/like"),
                .playlistSubscriptions: .init("like/like"),
                .collectionAlbums: .init("browse/FEmusic_liked_albums"),
                .collectionArtists: .init("browse/FEmusic_library_corpus_artists"),
                .albumDetail: .init("browse/MPRE"),
                .artistDetail: .init("browse/UC"),
                .artistAlbums: .init("browse/MPAD"),
                .similarArtists: .init("browse/UC"),
                .personalizedSuggestions: .init("next"),
                .toplists: .init("browse/FEmusic_charts"),
                .toplistSongs: .init("browse/VL"),
                .recommendedPlaylists: .init("browse/FEmusic_home"),
                .recommendedSongs: .init("browse/FEmusic_home"),
                .personalFM: .init("next"),
                .intelligenceList: .init("next"),
                .newAlbums: .init("browse/FEmusic_new_releases_albums"),
                .topArtists: .init("browse/FEmusic_charts"),
                .lyrics: .init("browse/lyrics"),
                .comments: .init("next/comments"),
            ],
            homeModules: [.discovery(.playlists), .discovery(.trending), .albums, .artists],
            homeFeed: [
                .init(slot: .playlists, title: String(localized: "推荐歌单"), layout: .playlists),
                .init(slot: .trending, title: String(localized: "精选歌曲"), layout: .songs),
            ],
            audioSource: NativePlatformAudioSource(provider: .youtubeMusic),
            homeContinuousMix: .personalFM,
            namesOwnQualityTiers: true,
            commentsNeedLogin: false,
            sessionFingerprint: { sessionStore.fingerprint },
            likedSongsAlwaysAvailable: true
        )
        if let creds = loadStoredCredentials(),
           let parsed = YouTubeMusicSession.parse(credentials: creds, requireUserID: true) {
            sessionStore.replace(parsed)
            cachedProfile = loadStoredProfile() ?? PlatformProfile(userID: parsed.userID, nickname: parsed.userID)
        }
    }

    // MARK: - Keychain Persistence Helpers

    private func loadStoredCredentials() -> [String: String]? {
        guard let data = ProviderCredentialDefaults.shared.data(forKey: Self.sessionKey) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    private func saveStoredCredentials(_ credentials: [String: String]) throws {
        let data = try JSONEncoder().encode(credentials)
        guard ProviderCredentialDefaults.shared.set(data, forKey: Self.sessionKey) else {
            throw MusicProviderError.storage(ProviderCredentialDefaults.shared.lastError ?? errSecIO)
        }
    }

    private func loadStoredProfile() -> PlatformProfile? {
        guard let dict = ProviderCredentialDefaults.shared.dictionary(forKey: Self.profileKey),
              let userID = dict["userID"] as? String, !userID.isEmpty else { return nil }
        return PlatformProfile(
            userID: userID,
            nickname: (dict["nickname"] as? String) ?? userID,
            avatarURL: dict["avatarURL"] as? String
        )
    }

    private func saveStoredProfile(_ profile: PlatformProfile) {
        var dict: [String: Any] = ["userID": profile.userID, "nickname": profile.nickname]
        if let avatar = profile.avatarURL { dict["avatarURL"] = avatar }
        ProviderCredentialDefaults.shared.set(dict, forKey: Self.profileKey)
    }

    // MARK: - PlatformSession

    var hasSession: Bool { currentSession != nil }

    func sessionUserID(among saved: [MusicAccount]) -> String {
        if let id = currentSession?.userID, !id.isEmpty { return id }
        return saved.first { $0.provider == .youtubeMusic }?.userID ?? ""
    }

    var activeUserID: String { currentSession?.userID ?? "" }

    var sessionCredentials: [String: String] {
        guard let currentSession else { return [:] }
        var creds = currentSession.rawCredentials
        creds["userid"] = currentSession.userID
        if !currentSession.visitor.isEmpty { creds["visitor"] = currentSession.visitor }
        return creds
    }

    var sessionProfile: PlatformProfile? { cachedProfile }

    func restoreSession(_ account: MusicAccount) throws {
        guard var parsed = YouTubeMusicSession.parse(credentials: account.credentials, fallbackUserID: account.userID) else {
            throw ProviderRequestError.needLogin
        }
        if parsed.userID.isEmpty { parsed.userID = account.userID }
        if let savedMembership = account.membership?.membership {
            if savedMembership == .premium { parsed.premium = true }
            else if savedMembership == .none { parsed.premium = false }
        }
        var creds = account.credentials
        creds["userid"] = parsed.userID
        parsed.rawCredentials = creds
        try saveStoredCredentials(creds)
        let profile = PlatformProfile(userID: parsed.userID, nickname: account.nickname, avatarURL: account.avatarURL)
        saveStoredProfile(profile)
        let restoredSession = parsed
        sessionStore.replace(restoredSession)
        cachedProfile = profile
    }

    func adoptRenewedSession(_ credentials: [String: String]) {
        guard let parsed = YouTubeMusicSession.parse(credentials: credentials, fallbackUserID: activeUserID) else { return }
        try? saveStoredCredentials(credentials)
        sessionStore.replace(parsed)
    }

    func clearSession() throws {
        ProviderCredentialDefaults.shared.removeObject(forKey: Self.sessionKey)
        ProviderCredentialDefaults.shared.removeObject(forKey: Self.profileKey)
        sessionStore.replace(nil)
        cachedProfile = nil
    }

    func clearTransientCache() {
        let client = self.client
        Task { await client.invalidateCaches() }
    }

    func makeQRLogin() -> PlatformQRLogin? {
        YouTubeMusicLogin(client: client)
    }

    func refreshSessionProfile() async -> Bool {
        guard currentSession != nil else { return false }
        guard let (profile, isPremium, visitor) = try? await client.verifyIdentity(initial: false) else {
            return false
        }
        if let isPremium {
            sessionStore.updatePremium(isPremium)
        }
        if let visitor, !visitor.isEmpty {
            sessionStore.updateVisitor(visitor)
        }
        let changed = cachedProfile != profile
        cachedProfile = profile
        saveStoredProfile(profile)
        return changed
    }

    func identify(credentials: [String: String], nickname: String, readsProfile: Bool) async throws -> PlatformProfile {
        guard let parsed = YouTubeMusicSession.parse(credentials: credentials) else {
            throw ProviderRequestError.needLogin
        }
        if !readsProfile && !parsed.userID.isEmpty {
            return PlatformProfile(userID: parsed.userID, nickname: nickname.isEmpty ? parsed.userID : nickname)
        }
        let (profile, _, _) = try await client.verifyIdentity(initial: false, overrideSession: parsed)
        return profile
    }

    func acceptsImported(_ account: MusicAccount) -> Bool {
        account.provider == .youtubeMusic
            && YouTubeMusicSession.parse(credentials: account.credentials, fallbackUserID: account.userID) != nil
    }

    func validity(of account: MusicAccount) async throws -> MusicAccountValidity {
        guard let parsed = YouTubeMusicSession.parse(credentials: account.credentials, fallbackUserID: account.userID) else {
            return .invalid
        }
        do {
            _ = try await client.verifyIdentity(initial: false, overrideSession: parsed)
            return .valid
        } catch ProviderRequestError.needLogin {
            return .invalid
        } catch let ProviderRequestError.httpStatus(code, _) where code == 401 {
            return .invalid
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .unknown
        }
    }

    func membership(of account: MusicAccount) async throws -> (MusicMembership, PlatformProfile?) {
        guard let parsed = YouTubeMusicSession.parse(credentials: account.credentials, fallbackUserID: account.userID) else {
            return (.unknown, nil)
        }
        let (profile, detectedPremium, _) = try await client.verifyIdentity(initial: false, overrideSession: parsed)

        let active = currentSession
        let isSameActive = active?.userID == parsed.userID && active?.fingerprint == parsed.fingerprint
        var finalPremium = detectedPremium
        if finalPremium == nil && isSameActive {
            finalPremium = active?.premium
        }
        if let finalPremium, isSameActive {
            sessionStore.updatePremium(finalPremium)
        }
        if isSameActive {
            cachedProfile = profile
            saveStoredProfile(profile)
        }

        let membership: MusicMembership
        switch finalPremium {
        case .some(true): membership = .premium
        case .some(false): membership = .none
        case .none: membership = .unknown
        }
        return (membership, profile)
    }

    // MARK: - PlatformSongCatalog & PlatformSongDetails

    func registerReferences(of song: ProviderSong) {
        PluginDataSongCatalog.registerReferences(of: song, provider: .youtubeMusic,
                                                 artistsKey: YouTubeMusicKeys.artists,
                                                 albumKey: YouTubeMusicKeys.album)
    }

    func credits(of song: ProviderSong, names: (artists: [ArtistRef], album: AlbumRef)) -> (artists: [ArtistRef], album: AlbumRef) {
        PluginDataSongCatalog.credits(of: song, provider: .youtubeMusic, names: names,
                                      artistsKey: YouTubeMusicKeys.artists,
                                      albumKey: YouTubeMusicKeys.album)
    }

    private func lookupSongs(videoIDs: [String]) async throws -> [ProviderSong] {
        let validIDs = Array(NSOrderedSet(array: videoIDs.filter { !YouTubeMusicParser.videoID($0).isEmpty })) as? [String] ?? []
        guard !validIDs.isEmpty else { return [] }
        let allowed = Set(validIDs)
        var found: [ProviderSong] = []
        var offset = 0
        while offset < validIDs.count {
            let batch = Array(validIDs[offset..<min(offset + 50, validIDs.count)])
            offset += 50
            let data = try await client.read(path: "music/get_queue", body: ["videoIds": batch], ttl: 45)
            guard let queueDatas = data["queueDatas"] else { continue }
            let parsed = YouTubeMusicParser.parseItems(queueDatas).songs.filter { allowed.contains($0.platformHandle) }
            found.append(contentsOf: parsed)
        }
        return found
    }

    func songDetails(ids: [Int]) async throws -> SongDetailPage {
        let store = PlatformCatalogStore.shared
        let catalogSongs = try ids.map { try store.song($0) }
        let fetched = (try? await lookupSongs(videoIDs: catalogSongs.map(\.platformHandle))) ?? []
        let byHandle = Dictionary(fetched.map { ($0.platformHandle, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = catalogSongs.map { byHandle[$0.platformHandle] ?? $0 }
        return .init(songs: try store.tracks(merged), privileges: nil)
    }

    // MARK: - PlatformSearching & PlatformSearchKeywords

    private static let songFilter = "EgWKAQIIAWoMEA4QChADEAQQCRAF"
    private static let videoFilter = "EgWKAQIQAWoMEA4QChADEAQQCRAF"
    private static let albumFilter = "EgWKAQIYAWoMEA4QChADEAQQCRAF"
    private static let artistFilter = "EgWKAQIgAWoMEA4QChADEAQQCRAF"
    private static let playlistFilter = "Eg-KAQwIABAAGAAgACgBMABqChAEEAMQCRAFEAo%3D"

    private func stripVideoPrefix(_ text: String) -> (isVideo: Bool, cleaned: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = Self.videoPrefixRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let range = Range(match.range, in: trimmed) else {
            return (false, trimmed)
        }
        return (true, String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func search(_ keyword: String, kind: SearchKind, limit: Int, offset: Int) async throws -> SearchPage {
        let store = PlatformCatalogStore.shared
        let (videoRequested, cleaned) = stripVideoPrefix(keyword)
        guard !cleaned.isEmpty, limit > 0 else {
            return SearchPage(songs: nil, albums: nil, artists: nil, playlists: nil,
                              songCount: 0, albumCount: 0, artistCount: 0, playlistCount: 0)
        }
        if videoRequested && kind != .songs {
            return SearchPage(songs: nil, albums: [], artists: [], playlists: [],
                              songCount: 0, albumCount: 0, artistCount: 0, playlistCount: 0)
        }

        // Pasted YouTube / YouTube Music URL import.
        if YouTubeMusicParser.isYouTubeLink(cleaned) {
            guard kind == .songs, offset == 0, let vid = YouTubeMusicParser.youtubeLinkVideoID(cleaned) else {
                return SearchPage(songs: [], albums: [], artists: [], playlists: [],
                                  songCount: 0, albumCount: 0, artistCount: 0, playlistCount: 0)
            }
            let found = try await lookupSongs(videoIDs: [vid])
            let tracks = try store.tracks(Array(found.prefix(limit)))
            return SearchPage(songs: tracks, albums: nil, artists: nil, playlists: nil,
                              songCount: tracks.count, albumCount: nil, artistCount: nil, playlistCount: nil)
        }

        let params: String
        switch kind {
        case .songs: params = videoRequested ? Self.videoFilter : Self.songFilter
        case .albums: params = Self.albumFilter
        case .artists: params = Self.artistFilter
        case .playlists: params = Self.playlistFilter
        }

        var initial = try await client.read(path: "search", body: ["query": cleaned, "params": params], ttl: 30)
        if kind == .songs && !videoRequested && YouTubeMusicParser.shelf(initial) == nil
            && YouTubeMusicParser.first(initial, keys: "musicNoResultsRenderer") != nil {
            initial = try await client.read(path: "search", body: ["query": cleaned, "params": Self.videoFilter], ttl: 30)
        }

        let target = max(0, offset) + limit
        switch kind {
        case .songs:
            let (items, more) = try await client.collect(path: "search", initial: initial, target: target, key: { $0.platformHandle }) { data in
                let block = YouTubeMusicParser.shelf(data)
                let songs = block.map { YouTubeMusicParser.parseItems($0).songs } ?? []
                let next = block.map(YouTubeMusicParser.token) ?? ""
                return (songs, next, true)
            }
            let slice = Array(items.dropFirst(max(0, offset)).prefix(limit))
            let tracks = try store.tracks(slice)
            let total = more ? max(offset + tracks.count + limit, items.count) : items.count
            return SearchPage(songs: tracks, albums: nil, artists: nil, playlists: nil,
                              songCount: total, albumCount: nil, artistCount: nil, playlistCount: nil)

        case .albums:
            let (items, more) = try await client.collect(path: "search", initial: initial, target: target, key: { $0.id }) { data in
                let block = YouTubeMusicParser.shelf(data)
                let albums = block.map { YouTubeMusicParser.parseItems($0).albums } ?? []
                let next = block.map(YouTubeMusicParser.token) ?? ""
                return (albums, next, true)
            }
            let slice = Array(items.dropFirst(max(0, offset)).prefix(limit))
            let mapped = try store.registerSearchAlbums(slice, provider: .youtubeMusic)
            let total = more ? max(offset + mapped.count + limit, items.count) : items.count
            return SearchPage(songs: nil, albums: mapped, artists: nil, playlists: nil,
                              songCount: nil, albumCount: total, artistCount: nil, playlistCount: nil)

        case .artists:
            let (items, more) = try await client.collect(path: "search", initial: initial, target: target, key: { $0.id }) { data in
                let block = YouTubeMusicParser.shelf(data)
                let artists = block.map { YouTubeMusicParser.parseItems($0).artists } ?? []
                let next = block.map(YouTubeMusicParser.token) ?? ""
                return (artists, next, true)
            }
            let slice = Array(items.dropFirst(max(0, offset)).prefix(limit))
            let mapped = try store.registerSearchArtists(slice, provider: .youtubeMusic)
            let total = more ? max(offset + mapped.count + limit, items.count) : items.count
            return SearchPage(songs: nil, albums: nil, artists: mapped, playlists: nil,
                              songCount: nil, albumCount: nil, artistCount: total, playlistCount: nil)

        case .playlists:
            let (items, more) = try await client.collect(path: "search", initial: initial, target: target, key: { $0.reference.pluginData?[YouTubeMusicKeys.handle]?.string ?? String($0.id) }) { data in
                let block = YouTubeMusicParser.shelf(data)
                let playlists = block.map { YouTubeMusicParser.parseItems($0).playlists } ?? []
                let next = block.map(YouTubeMusicParser.token) ?? ""
                return (playlists, next, true)
            }
            let slice = Array(items.dropFirst(max(0, offset)).prefix(limit))
            let mapped = try slice.map { try store.playlist($0) }
            let total = more ? max(offset + mapped.count + limit, items.count) : items.count
            return SearchPage(songs: nil, albums: nil, artists: nil, playlists: mapped,
                              songCount: nil, albumCount: nil, artistCount: nil, playlistCount: total)
        }
    }

    func searchKeywords(for keyword: String, limit: Int) async throws -> [String] {
        let (isVideo, cleaned) = stripVideoPrefix(keyword)
        guard !cleaned.isEmpty, limit > 0, !YouTubeMusicParser.isYouTubeLink(cleaned) else { return [] }
        let data = try await client.read(path: "music/get_search_suggestions", body: ["input": cleaned], ttl: 30)
        guard let contents = data["contents"] else { return [] }
        let suggestions = YouTubeMusicParser.findAll(contents, keys: ["searchSuggestionRenderer", "historySuggestionRenderer"]).compactMap { row -> String? in
            let q = YouTubeMusicParser.str(((row["navigationEndpoint"] as? [String: Any])?["searchEndpoint"] as? [String: Any])?["query"])
            let text = q.isEmpty ? YouTubeMusicParser.label(row["suggestion"]) : q
            return text.isEmpty ? nil : text
        }
        let prefix = isVideo ? "video: " : ""
        return SearchKeywords.unique(suggestions, excluding: cleaned, limit: limit).map { prefix + $0 }
    }

    // MARK: - PlatformPlayback & PlatformAudioQualities

    private static let supportedTiers: [AudioQuality] = [.standard, .higher, .exhigh]

    private func targetAudioQuality(from quality: ProviderAudioQuality) -> AudioQuality {
        switch quality {
        case .standard: return .standard
        case .higher: return .higher
        case .exhigh, .lossless, .hires, .sky, .jymaster: return .exhigh
        }
    }

    func stream(for song: ProviderSong, quality: ProviderAudioQuality, level: String, single: Bool) async throws -> PlatformStream {
        let extraction = try await client.resolvePlayer(videoID: song.platformHandle)
        let playable = extraction.playable
        if playable.isEmpty {
            if single {
                throw PlaybackRestriction(reason: extraction.failureReason ?? providerLocalized("该曲目暂无法播放", "Track unavailable"))
            }
            return PlatformStream(url: nil)
        }
        let target = targetAudioQuality(from: quality)
        let maxIdx = Self.supportedTiers.firstIndex(of: target) ?? (Self.supportedTiers.count - 1)
        let eligible = playable.filter { stream in
            guard let idx = Self.supportedTiers.firstIndex(of: stream.quality) else { return true }
            return idx <= maxIdx
        }.sorted { a, b in
            if a.isProgressiveMP4 != b.isProgressiveMP4 { return !a.isProgressiveMP4 }
            let ia = Self.supportedTiers.firstIndex(of: a.quality) ?? 0
            let ib = Self.supportedTiers.firstIndex(of: b.quality) ?? 0
            if ia != ib { return ia > ib }
            return (a.bitrate ?? 0) > (b.bitrate ?? 0)
        }
        guard let chosen = eligible.first ?? playable.first else {
            if single {
                throw PlaybackRestriction(reason: extraction.failureReason ?? providerLocalized("该曲目暂无法播放", "Track unavailable"))
            }
            return PlatformStream(url: nil)
        }
        if extraction.hasHighQualityAAC && currentSession != nil {
            sessionStore.updatePremium(true)
        }
        return PlatformStream(
            url: YouTubeMusicClient.decorateStreamURL(chosen),
            durationMS: chosen.durationMS,
            bitrate: chosen.bitrate,
            size: chosen.size,
            format: chosen.format,
            level: chosen.quality.rawValue
        )
    }

    func qualityOptions(for song: ProviderSong, id: Int) async throws -> [AudioQualityOption] {
        let extraction = try await client.resolvePlayer(videoID: song.platformHandle)
        if extraction.streams.isEmpty {
            if let reason = extraction.failureReason {
                throw PlaybackRestriction(reason: reason)
            }
            return []
        }
        var options: [AudioQualityOption] = []
        for tier in Self.supportedTiers {
            guard let best = extraction.streams.first(where: { $0.quality == tier }) else { continue }
            var option = AudioQualityOption(quality: tier, title: best.title)
            if best.isRestricted, let reason = best.restrictionReason {
                option = option.restricted(reason)
            }
            options.append(option)
        }
        return options
    }

    func knownQualities(for song: ProviderSong, id: Int) async throws -> [AudioQuality] {
        let isPrem = await client.cachedPremium() ?? currentSession?.premium ?? false
        return isPrem ? [.standard, .higher, .exhigh] : [.standard, .higher]
    }

    // MARK: - PlatformLibrary, PlatformLikedSongs, PlatformRecentPlays

    private func requireSignedIn() throws {
        guard currentSession != nil else { throw ProviderRequestError.needLogin }
    }

    func userPlaylists() async throws -> [PlaylistSummary] {
        try requireSignedIn()
        let browseID = "FEmusic_liked_playlists"
        let initial = try await client.browse(browseID, ttl: 20)
        let (items, _) = try await client.collect(
            path: "browse",
            initial: initial,
            browseBody: ["browseId": browseID],
            key: { (item: ProviderPlaylist) in item.reference.pluginData?[YouTubeMusicKeys.handle]?.string ?? String(item.id) }
        ) { data -> ([ProviderPlaylist], String, Bool) in
            guard let block = YouTubeMusicParser.shelf(data) else { return ([], "", false) }
            return (YouTubeMusicParser.parseItems(block).playlists, YouTubeMusicParser.token(block), false)
        }
        let store = PlatformCatalogStore.shared
        let uid = activeUserID
        return try items.map { raw in
            var item = raw
            let pid = item.reference.pluginData?[YouTubeMusicKeys.handle]?.string ?? ""
            let isLiked = pid == "LM" || item.reference.pluginData?[YouTubeMusicKeys.liked]?.bool == true
            let isOwned = (item.isOwned == true) || isLiked
            item.isOwned = isOwned
            item.ownerID = isOwned ? uid : nil
            item.isSubscribed = !isOwned
            return try store.playlist(item, owned: isOwned, liked: isLiked, chart: false)
        }
    }

    func likedSongs() async throws -> [Track] {
        try requireSignedIn()
        let liked = YouTubeMusicParser.makePlaylist(
            id: "LM",
            title: providerLocalized("我喜欢的音乐", "Liked Music"),
            coverURL: nil,
            isLiked: true,
            isOwned: true,
            ownerID: activeUserID
        )
        let content = try await loadPlaylistContent(liked, target: Int.max, fresh: false)
        return try PlatformCatalogStore.shared.tracks(content.songs)
    }

    func likedSongs(among playlists: [PlaylistSummary]) async throws -> [Track] {
        if let liked = playlists.first(where: \.isLikedSongsList) {
            return try await MusicLibrary.playlistDetail(id: liked.id).playlist.tracks
        }
        return try await likedSongs()
    }

    func recentSongs(limit: Int) async throws -> [RecentSongPlayRecord] {
        try requireSignedIn()
        let browseID = "FEmusic_history"
        let initial = try await client.browse(browseID, ttl: 20)
        let (songs, _) = try await client.collect(
            path: "browse",
            initial: initial,
            browseBody: ["browseId": browseID],
            target: max(1, limit)
        ) { data -> ([ProviderSong], String, Bool) in
            let block = YouTubeMusicParser.first(data, keys: "sectionListRenderer", "sectionListContinuation")
                ?? YouTubeMusicParser.shelf(data)
            guard let block else { return ([], "", false) }
            return (YouTubeMusicParser.parseItems(block).songs, YouTubeMusicParser.token(block), false)
        }
        let tracks = try PlatformCatalogStore.shared.tracks(Array(songs.prefix(limit)))
        let unknownDate = Date(timeIntervalSince1970: 0)
        return tracks.map { RecentSongPlayRecord(song: $0, playedAt: unknownDate) }
    }

    // MARK: - PlatformPlaylistReading, Editing, Favorites & Subscriptions

    private func collectPlaylistTracks(initial: [String: Any], target: Int = Int.max, fresh: Bool = false) async throws -> (songs: [ProviderSong], more: Bool) {
        let (items, more) = try await client.collect(path: "browse", initial: initial, target: target, fresh: fresh) { data -> ([ProviderSong], String, Bool) in
            guard let block = YouTubeMusicParser.shelf(data, playlist: true) else { return ([], "", true) }
            let songs = YouTubeMusicParser.parseItems(block).songs
            return (songs, YouTubeMusicParser.token(block), true)
        }
        return (items, more)
    }

    private func loadPlaylistContent(_ item: ProviderPlaylist, target: Int = Int.max, fresh: Bool = false) async throws -> PlatformPlaylistContent {
        let data = item.reference.pluginData
        let pid = YouTubeMusicParser.listID(data?[YouTubeMusicKeys.handle]?.string ?? String(item.id))
        let kind = data?[YouTubeMusicKeys.kind]?.string ?? "playlist"
        let isChart = kind == "chart"
        if kind == "radio" {
            let songs = try await watchRadio(seedVideoID: nil, playlistID: pid)
            return PlatformPlaylistContent(playlist: item, songs: songs, isOwned: false, isLiked: false, isChart: false, description: nil)
        }
        if pid == "LM" { try requireSignedIn() }
        let params = data?[YouTubeMusicKeys.params]?.string
        let response = try await client.browse("VL" + pid, params: params, ttl: 30, fresh: fresh)
        let h = YouTubeMusicParser.header(response)
        let (songs, more) = try await collectPlaylistTracks(initial: response, target: target, fresh: fresh)
        let isOwned = YouTubeMusicParser.first(response, keys: "musicEditablePlaylistDetailHeaderRenderer", "musicPlaylistEditHeaderRenderer") != nil
        let isLiked = pid == "LM"
        let likeButton = YouTubeMusicParser.first(h["buttons"], keys: "likeButtonRenderer")
        let isSubscribed: Bool
        if let likeStatus = likeButton?["likeStatus"] as? String {
            isSubscribed = likeStatus == "LIKE"
        } else {
            isSubscribed = item.isSubscribed ?? false
        }
        let title = YouTubeMusicParser.label(h["title"])
        let cover = YouTubeMusicParser.cover(h) ?? item.coverURL?.absoluteString
        let creator = YouTubeMusicParser.label(((h["facepile"] as? [String: Any])?["avatarStackViewModel"] as? [String: Any])?["text"])
        let desc = YouTubeMusicParser.headerDescription(h)

        let updated = YouTubeMusicParser.makePlaylist(
            id: pid,
            title: title.isEmpty ? item.name : title,
            coverURL: cover,
            trackCount: more ? max(item.trackCount, songs.count) : songs.count,
            creatorName: creator.isEmpty ? item.creatorName : creator,
            isLiked: isLiked,
            isOwned: isOwned,
            isSubscribed: isSubscribed,
            ownerID: isOwned ? activeUserID : item.ownerID,
            kind: kind,
            params: params
        )
        return PlatformPlaylistContent(
            playlist: updated,
            songs: songs,
            isOwned: isOwned,
            isLiked: isLiked,
            isChart: isChart,
            description: desc
        )
    }

    func loadPlaylist(_ item: ProviderPlaylist, id: Int) async throws -> PlatformPlaylistContent {
        try await loadPlaylistContent(item, target: Int.max, fresh: false)
    }

    private func editablePlaylistID(for id: Int) throws -> (playlist: ProviderPlaylist, pid: String) {
        try requireSignedIn()
        let playlist = try PlatformCatalogStore.shared.catalogPlaylist(id)
        let data = playlist.reference.pluginData
        let pid = YouTubeMusicParser.listID(data?[YouTubeMusicKeys.handle]?.string ?? "")
        let isLiked = pid == "LM" || data?[YouTubeMusicKeys.liked]?.bool == true
        guard !pid.isEmpty, !isLiked, playlist.isOwned != false else {
            throw ProviderRequestError.unknown(providerLocalized("无权编辑此歌单", "Cannot edit this playlist"))
        }
        return (playlist, pid)
    }

    func createPlaylist(name: String, isPrivate: Bool) async throws -> Int {
        try requireSignedIn()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw ProviderRequestError.unknown(providerLocalized("歌单名称不能为空", "Playlist name cannot be empty"))
        }
        let res = try await client.write(path: "playlist/create", body: [
            "title": title,
            "description": "",
            "privacyStatus": isPrivate ? "PRIVATE" : "PUBLIC"
        ])
        let rawID = YouTubeMusicParser.str(res["playlistId"])
        guard !rawID.isEmpty else {
            throw ProviderRequestError.unknown(providerLocalized("创建歌单失败", "Failed to create playlist"))
        }
        let pid = YouTubeMusicParser.listID(rawID)
        let created = YouTubeMusicParser.makePlaylist(
            id: pid, title: title, coverURL: nil, trackCount: 0,
            isLiked: false, isOwned: true, isSubscribed: false, ownerID: activeUserID
        )
        let summary = try PlatformCatalogStore.shared.playlist(created, owned: true)
        return summary.id
    }

    func deletePlaylist(id: Int) async throws {
        let (_, pid) = try editablePlaylistID(for: id)
        _ = try await client.write(path: "playlist/delete", body: ["playlistId": pid])
    }

    func renamePlaylist(id: Int, name: String) async throws -> String {
        let (_, pid) = try editablePlaylistID(for: id)
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw ProviderRequestError.unknown(providerLocalized("歌单名称不能为空", "Playlist name cannot be empty"))
        }
        let res = try await client.write(path: "browse/edit_playlist", body: [
            "playlistId": pid,
            "actions": [["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": title]]
        ])
        let returned = YouTubeMusicParser.str(res["playlistName"])
        let finalName = returned.isEmpty ? title : returned
        PlatformCatalogStore.shared.catalog.playlists[id]?.name = finalName
        PlatformCatalogStore.shared.persist()
        return finalName
    }

    func updatePlaylistTracks(id: Int, trackIDs: [Int], adding: Bool) async throws {
        let (playlist, pid) = try editablePlaylistID(for: id)
        guard !trackIDs.isEmpty else { return }
        let store = PlatformCatalogStore.shared
        let songs = try trackIDs.map { try store.song($0) }

        var actions: [[String: Any]] = []
        if adding {
            for song in songs {
                let vid = YouTubeMusicParser.videoID(song.platformHandle)
                guard !vid.isEmpty else { continue }
                actions.append([
                    "action": "ACTION_ADD_VIDEO",
                    "addedVideoId": vid,
                    "dedupeOption": "DEDUPE_OPTION_SKIP"
                ])
            }
        } else {
            let allHaveSetID = songs.allSatisfy {
                !(($0.reference.pluginData?[YouTubeMusicKeys.setVideoID]?.string ?? "").isEmpty)
            }
            if allHaveSetID {
                for song in songs {
                    let vid = song.platformHandle
                    guard let setID = song.reference.pluginData?[YouTubeMusicKeys.setVideoID]?.string,
                          !setID.isEmpty else { continue }
                    actions.append([
                        "action": "ACTION_REMOVE_VIDEO",
                        "removedVideoId": vid,
                        "setVideoId": setID
                    ])
                }
            } else {
                let freshContent = try await loadPlaylistContent(playlist, target: Int.max, fresh: true)
                var setIDsByVideo: [String: [String]] = [:]
                for s in freshContent.songs {
                    if let setID = s.reference.pluginData?[YouTubeMusicKeys.setVideoID]?.string, !setID.isEmpty {
                        setIDsByVideo[s.platformHandle, default: []].append(setID)
                    }
                }
                for song in songs {
                    let vid = song.platformHandle
                    var candidates = setIDsByVideo[vid] ?? []
                    let supplied = song.reference.pluginData?[YouTubeMusicKeys.setVideoID]?.string
                    let matchedIndex: Int?
                    if let supplied, !supplied.isEmpty {
                        matchedIndex = candidates.firstIndex(of: supplied)
                    } else {
                        matchedIndex = candidates.isEmpty ? nil : 0
                    }
                    guard let idx = matchedIndex else { continue }
                    let chosenSetID = candidates.remove(at: idx)
                    setIDsByVideo[vid] = candidates
                    actions.append([
                        "action": "ACTION_REMOVE_VIDEO",
                        "removedVideoId": vid,
                        "setVideoId": chosenSetID
                    ])
                }
            }
        }

        var offset = 0
        while offset < actions.count {
            let batch = Array(actions[offset..<min(offset + 50, actions.count)])
            offset += 50
            _ = try await client.write(path: "browse/edit_playlist", body: [
                "playlistId": pid,
                "actions": batch
            ])
        }
    }

    func setLiked(_ song: ProviderSong, liked: Bool) async throws {
        try requireSignedIn()
        let vid = YouTubeMusicParser.videoID(song.platformHandle)
        guard !vid.isEmpty else { throw MusicProviderError.missingTrack }
        _ = try await client.write(path: liked ? "like/like" : "like/removelike", body: ["target": ["videoId": vid]])
    }

    func setPlaylistSubscribed(id: Int, subscribed: Bool) async throws {
        try requireSignedIn()
        let playlist = try PlatformCatalogStore.shared.catalogPlaylist(id)
        let pid = YouTubeMusicParser.listID(playlist.reference.pluginData?[YouTubeMusicKeys.handle]?.string ?? "")
        guard !pid.isEmpty, pid != "LM" else { throw MusicProviderError.unsupported }
        _ = try await client.write(path: subscribed ? "like/like" : "like/removelike", body: ["target": ["playlistId": pid]])
    }

    func canSubscribe(to detail: PlaylistDetail) -> Bool {
        if detail.specialType == 5 { return false }
        guard let item = PlatformCatalogStore.shared.catalog.playlists[detail.id] else { return true }
        let data = item.reference.pluginData
        if data?[YouTubeMusicKeys.fixed]?.bool == true { return false }
        let kind = data?[YouTubeMusicKeys.kind]?.string
        return kind != "radio" && kind != "chart" && data?[YouTubeMusicKeys.liked]?.bool != true
    }

    // MARK: - PlatformAlbumCollection & PlatformArtistFollowing

    func savedAlbums() async throws -> [AlbumSummary] {
        try requireSignedIn()
        let kind: YouTubeMusicParser.LibraryKind = .albums
        let initial = try await client.browse(kind.browseID, ttl: 20)
        let (albums, _) = try await client.collect(
            path: "browse",
            initial: initial,
            browseBody: ["browseId": kind.browseID],
            key: { $0.id }
        ) { data in
            let parsed = YouTubeMusicParser.parseLibraryPage(data, kind: kind)
            return (parsed.albums, parsed.next, parsed.bodyToken)
        }
        return try PlatformCatalogStore.shared.registerProviderAlbums(albums, provider: .youtubeMusic)
    }

    func setAlbumSaved(id: Int, saved: Bool) async throws {
        try requireSignedIn()
        let album = try PlatformCatalogStore.shared.catalogAlbum(id, on: .youtubeMusic)
        let data = try await client.browse(album.id, ttl: 20)
        let h = YouTubeMusicParser.header(data)
        let playlistID = YouTubeMusicParser.str(
            YouTubeMusicParser.first(h["buttons"], keys: "watchPlaylistEndpoint", "watchEndpoint")?["playlistId"]
            ?? YouTubeMusicParser.first(h["menu"], keys: "watchPlaylistEndpoint", "watchEndpoint")?["playlistId"]
        )
        guard !playlistID.isEmpty else {
            throw ProviderRequestError.unknown(providerLocalized("无法获取专辑收藏 ID", "Album playlist ID not found"))
        }
        _ = try await client.write(path: saved ? "like/like" : "like/removelike", body: ["target": ["playlistId": playlistID]])
    }

    func followedArtists() async throws -> [ArtistSummary] {
        try requireSignedIn()
        let kind: YouTubeMusicParser.LibraryKind = .artists
        let initial = try await client.browse(kind.browseID, ttl: 20)
        let (artists, _) = try await client.collect(
            path: "browse",
            initial: initial,
            browseBody: ["browseId": kind.browseID],
            key: { $0.id }
        ) { data in
            let parsed = YouTubeMusicParser.parseLibraryPage(data, kind: kind)
            return (parsed.artists, parsed.next, parsed.bodyToken)
        }
        return try PlatformCatalogStore.shared.registerFollowedArtists(artists, provider: .youtubeMusic)
    }

    func setArtistFollowed(id: Int, followed: Bool) async throws {
        try requireSignedIn()
        let artist = try PlatformCatalogStore.shared.catalogArtist(id, on: .youtubeMusic)
        guard artist.id.hasPrefix("UC") else { throw MusicProviderError.unsupported }
        _ = try await client.write(
            path: followed ? "subscription/subscribe" : "subscription/unsubscribe",
            body: ["channelIds": [artist.id]]
        )
    }

    // MARK: - PlatformAlbumReading, PlatformArtistReading, Tracks, Albums & Similar

    func album(id: Int) async throws -> AlbumDetailResponse {
        let store = PlatformCatalogStore.shared
        let catalogAlbum = try store.catalogAlbum(id, on: .youtubeMusic)
        let data = try await client.browse(catalogAlbum.id, ttl: 45)
        let h = YouTubeMusicParser.header(data)
        let strapRuns = YouTubeMusicParser.rows(
            ((h["straplineTextOne"] as? [String: Any])?["runs"]) ?? ((h["subtitle"] as? [String: Any])?["runs"])
        )
        let artists = YouTubeMusicParser.credits(strapRuns)
        let title = YouTubeMusicParser.label(h["title"]).isEmpty ? catalogAlbum.name : YouTubeMusicParser.label(h["title"])
        let cover = YouTubeMusicParser.cover(h) ?? catalogAlbum.coverURL?.absoluteString
        let desc = YouTubeMusicParser.headerDescription(h)
        let (rawSongs, _) = try await collectPlaylistTracks(initial: data)

        let enriched = rawSongs.map { song -> ProviderSong in
            var pluginData = song.reference.pluginData ?? [YouTubeMusicKeys.handle: .string(song.platformHandle)]
            pluginData[YouTubeMusicKeys.album] = ["id": .string(catalogAlbum.id), "name": .string(title)]
            if pluginData[YouTubeMusicKeys.artists] == nil && !artists.isEmpty {
                pluginData[YouTubeMusicKeys.artists] = .array(artists.map {
                    ["id": $0.id.map(JSONValue.string) ?? .null, "name": .string($0.name)]
                })
            }
            let artistName = song.artists.isEmpty
                ? (artists.isEmpty ? catalogAlbum.artistName : artists.map(\.name).joined(separator: " / "))
                : song.artists
            return ProviderSong(
                id: song.id,
                name: song.name,
                artists: artistName,
                album: title,
                coverURL: song.coverURL ?? cover.flatMap(URL.init(string:)),
                duration: song.duration,
                reference: .plugin(.youtubeMusic, pluginData),
                fee: song.fee
            )
        }
        let tracks = try store.tracks(enriched)

        let artistSummary: ArtistSummary?
        if let firstArtist = artists.first {
            let aid: Int
            if let rawID = firstArtist.id, !rawID.isEmpty {
                aid = PlatformCatalogStore.identifier(provider: .youtubeMusic, kind: "artist", value: rawID)
                if store.catalog.artists[aid] == nil {
                    store.catalog.artists[aid] = ProviderArtist(
                        id: rawID,
                        name: firstArtist.name,
                        coverURL: nil,
                        source: .youtubeMusic
                    )
                    store.persist()
                }
            } else {
                aid = 0
            }
            artistSummary = ArtistSummary(id: aid, name: firstArtist.name, picUrl: nil)
        } else if !catalogAlbum.artistName.isEmpty {
            artistSummary = ArtistSummary(id: 0, name: catalogAlbum.artistName, picUrl: nil)
        } else {
            artistSummary = nil
        }
        let detail = AlbumDetail(
            id: id,
            name: title,
            picUrl: cover,
            artist: artistSummary,
            publishTime: catalogAlbum.releaseDateMS ?? 0,
            description: desc,
            size: tracks.count
        )
        return AlbumDetailResponse(album: detail, songs: tracks)
    }

    private func loadArtistRaw(id: Int) async throws -> (catalog: ProviderArtist, data: [String: Any], topShelf: [String: Any]?, songs: [ProviderSong], summary: ArtistSummary) {
        let store = PlatformCatalogStore.shared
        let catalogArtist = try store.catalogArtist(id, on: .youtubeMusic)
        let data = try await client.browse(catalogArtist.id, ttl: 45)
        let h = YouTubeMusicParser.header(data)
        let topShelf = YouTubeMusicParser.first(data["contents"], keys: "musicShelfRenderer")
        let songs = topShelf.map { YouTubeMusicParser.parseItems($0).songs } ?? []
        let name = YouTubeMusicParser.label(h["title"]).isEmpty ? catalogArtist.name : YouTubeMusicParser.label(h["title"])
        let cover = YouTubeMusicParser.cover(h) ?? catalogArtist.coverURL?.absoluteString
        let desc = YouTubeMusicParser.headerDescription(h)
        let summary = ArtistSummary(id: id, name: name, picUrl: cover, briefDesc: desc)
        return (catalogArtist, data, topShelf, songs, summary)
    }

    func artist(id: Int) async throws -> ArtistPage {
        let loaded = try await loadArtistRaw(id: id)
        let tracks = try PlatformCatalogStore.shared.tracks(loaded.songs)
        return ArtistPage(artist: loaded.summary, hotSongs: tracks)
    }

    func artistTracks(id: Int, limit: Int, offset: Int) async throws -> (name: String, tracks: [Track], hasMore: Bool) {
        let loaded = try await loadArtistRaw(id: id)
        let ep = ((loaded.topShelf?["bottomEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])
            ?? YouTubeMusicParser.first(loaded.topShelf?["title"], keys: "browseEndpoint")
        let target = max(0, offset) + max(1, limit)
        if let browseID = ep?["browseId"] as? String, !browseID.isEmpty {
            let expanded = try await client.browse(browseID, params: ep?["params"] as? String, ttl: 45)
            let (all, more) = try await collectPlaylistTracks(initial: expanded, target: target)
            let slice = Array(all.dropFirst(max(0, offset)).prefix(limit))
            let tracks = try PlatformCatalogStore.shared.tracks(slice)
            return (loaded.summary.name, tracks, more || (offset + slice.count < all.count))
        }
        let slice = Array(loaded.songs.dropFirst(max(0, offset)).prefix(limit))
        let tracks = try PlatformCatalogStore.shared.tracks(slice)
        return (loaded.summary.name, tracks, offset + slice.count < loaded.songs.count)
    }

    func artistAlbums(_ artist: ProviderArtist, limit: Int, offset: Int) async throws -> (albums: [ProviderAlbum], hasMore: Bool) {
        let data = try await client.browse(artist.id, ttl: 45)
        let target = max(0, offset) + max(1, limit)
        var collected: [ProviderAlbum] = []
        var seen = Set<String>()
        var hasMore = false

        func appendUnique(_ list: [ProviderAlbum]) {
            for item in list where seen.insert(item.id).inserted {
                collected.append(item)
            }
        }

        for block in YouTubeMusicParser.findAll(data["contents"], keys: ["musicCarouselShelfRenderer", "gridRenderer"]) {
            let sample = YouTubeMusicParser.parseItems(block).albums
            if sample.isEmpty { continue }
            let ep = YouTubeMusicParser.first(block["header"], keys: "browseEndpoint")
            let browseID = YouTubeMusicParser.str(ep?["browseId"])
            if browseID.isEmpty || !browseID.hasPrefix("MPAD") {
                appendUnique(sample)
            } else {
                if collected.count + sample.count >= target {
                    appendUnique(sample)
                    hasMore = true
                    break
                }
                if let full = try? await client.browse(browseID, params: ep?["params"] as? String, ttl: 45) {
                    let (expanded, more) = try await client.collect(path: "browse", initial: full, target: target, key: { (album: ProviderAlbum) in album.id }) { d -> ([ProviderAlbum], String, Bool) in
                        guard let g = YouTubeMusicParser.shelf(d) else { return ([], "", true) }
                        return (YouTubeMusicParser.parseItems(g).albums, YouTubeMusicParser.token(g), true)
                    }
                    appendUnique(expanded)
                    if more { hasMore = true; break }
                } else {
                    appendUnique(sample)
                }
            }
        }
        let slice = Array(collected.dropFirst(max(0, offset)).prefix(limit))
        return (slice, hasMore || (offset + slice.count < collected.count))
    }

    func similarArtists(id: Int) async throws -> [ArtistSummary] {
        let loaded = try await loadArtistRaw(id: id)
        var seen = Set<String>([loaded.catalog.id])
        let related = YouTubeMusicParser.parseItems(loaded.data["contents"]).artists.filter { seen.insert($0.id).inserted }
        return try PlatformCatalogStore.shared.registerProviderArtists(related, provider: .youtubeMusic)
    }

    private func watchNext(videoID: String?, playlistID: String?) async throws -> [String: Any] {
        var body: [String: Any] = [
            "isAudioOnly": true,
            "enablePersistentPlaylistPanel": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL"
        ]
        if let videoID, !videoID.isEmpty {
            body["videoId"] = videoID
            body["playlistId"] = playlistID ?? ("RDAMVM" + videoID)
        } else if let playlistID, !playlistID.isEmpty {
            body["playlistId"] = playlistID
        } else {
            throw MusicProviderError.missingTrack
        }
        return try await client.read(path: "next", body: body, ttl: 30)
    }

    private func watchRadio(seedVideoID: String?, playlistID: String? = nil) async throws -> [ProviderSong] {
        let data = try await watchNext(videoID: seedVideoID, playlistID: playlistID)
        guard let panel = YouTubeMusicParser.first(data["contents"], keys: "playlistPanelRenderer") else { return [] }
        var seen = Set<String>()
        if let seedVideoID { seen.insert(seedVideoID) }
        return YouTubeMusicParser.parseItems(panel).songs.filter { seen.insert($0.platformHandle).inserted }
    }

    func similarSongs(id: Int, limit: Int) async throws -> [Track] {
        let seed = try PlatformCatalogStore.shared.song(id)
        let vid = seed.platformHandle
        let next = try await watchNext(videoID: vid, playlistID: nil)
        let relatedTab = YouTubeMusicParser.watchTabID(next, kind: "RELATED")
        var songs: [ProviderSong] = []
        if !relatedTab.isEmpty, let relatedData = try? await client.browse(relatedTab, ttl: 30) {
            var seen = Set<String>([vid])
            songs = YouTubeMusicParser.parseItems(relatedData["contents"]).songs.filter { seen.insert($0.platformHandle).inserted }
        }
        if songs.isEmpty {
            songs = try await watchRadio(seedVideoID: vid)
        }
        return try PlatformCatalogStore.shared.tracks(Array(songs.prefix(max(1, limit))))
    }

    // MARK: - Discovery, Home, Charts, New Albums, Top Artists & Categories

    private func loadHome(needSongs: Bool, needPlaylists: Bool, fresh: Bool) async throws -> (songs: [ProviderSong], playlists: [ProviderPlaylist]) {
        let body: [String: Any] = ["browseId": "FEmusic_home"]
        let data = try await client.read(path: "browse", body: body, ttl: 120, fresh: fresh)
        guard let root = YouTubeMusicParser.first(data["contents"], keys: "sectionListRenderer") else {
            throw ProviderRequestError.decoding("Missing home sectionListRenderer")
        }
        let parsed = YouTubeMusicParser.parseItems(root)
        var songs = parsed.songs
        var playlists = parsed.playlists
        let cursor = YouTubeMusicParser.token(root)
        if !cursor.isEmpty && playlists.isEmpty && (!needSongs || songs.isEmpty) {
            if let more = try? await client.read(path: "browse", body: body, ttl: 120, fresh: fresh, cursor: cursor),
               let block = (more["continuationContents"] as? [String: Any])?["sectionListContinuation"] {
                let extra = YouTubeMusicParser.parseItems(block)
                songs.append(contentsOf: extra.songs)
                playlists.append(contentsOf: extra.playlists)
            }
        }
        var seenSongs = Set<String>()
        songs = songs.filter { seenSongs.insert($0.platformHandle).inserted }
        var seenPlaylists = Set<String>()
        playlists = playlists.filter {
            let key = $0.reference.pluginData?[YouTubeMusicKeys.handle]?.string ?? String($0.id)
            return seenPlaylists.insert(key).inserted
        }

        // Guest home feeds often contain only playlists: preview the first playlist to populate songs.
        if needSongs && songs.isEmpty && !playlists.isEmpty {
            if let featured = playlists.first(where: {
                let d = $0.reference.pluginData
                let pid = d?[YouTubeMusicKeys.handle]?.string ?? ""
                return d?[YouTubeMusicKeys.kind]?.string != "radio" && (pid != "LM" || currentSession != nil)
            }) {
                let d = featured.reference.pluginData
                let pid = YouTubeMusicParser.listID(d?[YouTubeMusicKeys.handle]?.string ?? "")
                if !pid.isEmpty,
                   let preview = try? await client.browse("VL" + pid, params: d?[YouTubeMusicKeys.params]?.string, ttl: 60),
                   let block = YouTubeMusicParser.shelf(preview, playlist: true) {
                    songs = Array(YouTubeMusicParser.parseItems(block).songs.prefix(12))
                }
            }
        }
        return (songs, playlists)
    }

    func homeFeed() async throws -> [HomeDiscoverySlot: HomeDiscoveryContent] {
        try await homeFeed(refresh: false)
    }

    func homeFeed(refresh: Bool) async throws -> [HomeDiscoverySlot: HomeDiscoveryContent] {
        let home = try await loadHome(needSongs: true, needPlaylists: true, fresh: refresh)
        let store = PlatformCatalogStore.shared
        let mappedPlaylists = try home.playlists.map { try store.playlist($0) }
        let mappedSongs = try store.tracks(home.songs)
        return [
            .playlists: .playlists(mappedPlaylists),
            .trending: .songs(mappedSongs)
        ]
    }

    func recommendedPlaylists(limit: Int) async throws -> [ProviderPlaylist] {
        let home = try await loadHome(needSongs: false, needPlaylists: true, fresh: false)
        return Array(home.playlists.prefix(max(1, limit)))
    }

    func recommendedSongs() async throws -> [Track] {
        let home = try await loadHome(needSongs: true, needPlaylists: false, fresh: false)
        return try PlatformCatalogStore.shared.tracks(home.songs)
    }

    func personalFM() async throws -> [Track] {
        let home = try await loadHome(needSongs: true, needPlaylists: false, fresh: false)
        guard let seed = home.songs.randomElement() else { return [] }
        let radioSongs = try await watchRadio(seedVideoID: seed.platformHandle)
        return try PlatformCatalogStore.shared.tracks(radioSongs)
    }

    func intelligenceList(songID: Int, playlistID: Int) async throws -> [Track] {
        let seed = try PlatformCatalogStore.shared.song(songID)
        let radioSongs = try await watchRadio(seedVideoID: seed.platformHandle)
        return try PlatformCatalogStore.shared.tracks(radioSongs)
    }

    func toplists() async throws -> [ProviderPlaylist] {
        let data = try await client.browse("FEmusic_charts", ttl: 120)
        var seen = Set<String>()
        return YouTubeMusicParser.parseItems(data["contents"]).playlists.compactMap { item -> ProviderPlaylist? in
            let pid = item.reference.pluginData?[YouTubeMusicKeys.handle]?.string ?? String(item.id)
            guard seen.insert(pid).inserted else { return nil }
            return YouTubeMusicParser.makePlaylist(
                id: pid,
                title: item.name,
                coverURL: item.coverURL?.absoluteString,
                trackCount: item.trackCount,
                creatorName: item.creatorName,
                kind: "chart",
                params: item.reference.pluginData?[YouTubeMusicKeys.params]?.string
            )
        }
    }

    func toplistPreview(id: Int) async throws -> ToplistPreview? {
        let item = try PlatformCatalogStore.shared.catalogPlaylist(id)
        let content = try await loadPlaylistContent(item, target: 10, fresh: false)
        let tracks = try PlatformCatalogStore.shared.tracks(Array(content.songs.prefix(10)))
        return (tracks, [:], [:])
    }

    func newAlbums(limit: Int, offset: Int) async throws -> [AlbumSummary] {
        let data = try await client.browse("FEmusic_new_releases_albums", ttl: 120)
        var seen = Set<String>()
        let albums = YouTubeMusicParser.parseItems(data["contents"]).albums.filter { seen.insert($0.id).inserted }
        let slice = Array(albums.dropFirst(max(0, offset)).prefix(max(1, limit)))
        return try PlatformCatalogStore.shared.registerProviderAlbums(slice, provider: .youtubeMusic)
    }

    func topArtists(limit: Int) async throws -> [ArtistSummary] {
        let data = try await client.browse("FEmusic_charts", ttl: 120)
        var seen = Set<String>()
        let artists = YouTubeMusicParser.parseItems(data["contents"]).artists.filter { seen.insert($0.id).inserted }
        return try PlatformCatalogStore.shared.registerProviderArtists(Array(artists.prefix(max(1, limit))), provider: .youtubeMusic)
    }

    // MARK: - PlatformExplore & PlatformCategoryPlaylists

    var exploreShelves: [ExploreShelf] { cachedExploreShelves }

    private static func encodedMoodCategoryID(browseID: String, params: String) -> String {
        "ytm:\(NativePlatformHTTP.percentEncode(browseID)):\(NativePlatformHTTP.percentEncode(params))"
    }

    func refreshExploreShelves() async -> Bool? {
        guard let directory = try? await client.browse("FEmusic_moods_and_genres", ttl: 300) else {
            return nil
        }
        var shelves: [ExploreShelf] = [.recommended]
        var endpoints: [String: (browseID: String, params: String?)] = [:]
        var seen = Set<String>()
        for btn in YouTubeMusicParser.findAll(directory["contents"], keys: ["musicNavigationButtonRenderer"]) {
            let ep = ((btn["clickCommand"] as? [String: Any])?["browseEndpoint"] as? [String: Any])
                ?? ((btn["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])
            let title = YouTubeMusicParser.label(btn["buttonText"])
            let browseID = YouTubeMusicParser.str(ep?["browseId"])
            let params = YouTubeMusicParser.str(ep?["params"])
            guard !title.isEmpty, !browseID.isEmpty else { continue }
            let encodedID = Self.encodedMoodCategoryID(browseID: browseID, params: params)
            guard seen.insert(encodedID).inserted else { continue }
            let endpoint = (browseID: browseID, params: params.isEmpty ? nil : params)
            endpoints[encodedID] = endpoint
            if !params.isEmpty { endpoints[params] = endpoint }
            endpoints[title.lowercased()] = endpoint
            shelves.append(ExploreShelf(title: title, feed: .category(encodedID), tier: .styles))
        }
        let changed = shelves.map(\.feed) != cachedExploreShelves.map(\.feed)
        cachedExploreShelves = shelves
        exploreCategoryEndpoints = endpoints
        return changed
    }

    func explorePage(_ feed: ExploreFeed, cursor: ExploreCursor) async throws -> ExplorePage {
        guard let category = feed.category else {
            guard cursor.offset == 0 else { return ExplorePage(playlists: [], next: nil) }
            return try await recommendedExplorePage()
        }
        let page = try await categoryPlaylists(category: category, order: "hot", limit: 30, offset: cursor.offset)
        let hasNext = (page.more == true) && !page.playlists.isEmpty
        return ExplorePage(
            playlists: page.playlists,
            next: hasNext ? ExploreCursor(offset: cursor.offset + page.playlists.count) : nil
        )
    }

    func categoryPlaylists(category: String, order: String, limit: Int, offset: Int) async throws -> CategoryPlaylistsPage {
        let key = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = PlatformCatalogStore.shared
        if key.isEmpty || ["recommended", "all", "推荐歌单", "全部", "热门歌单"].contains(key.lowercased()) {
            let home = try await loadHome(needSongs: false, needPlaylists: true, fresh: false)
            let slice = Array(home.playlists.dropFirst(max(0, offset)).prefix(max(1, limit)))
            let mapped = try slice.map { try store.playlist($0) }
            return CategoryPlaylistsPage(playlists: mapped, total: home.playlists.count, more: offset + slice.count < home.playlists.count)
        }

        if exploreCategoryEndpoints.isEmpty {
            _ = await refreshExploreShelves()
        }
        let matchedEndpoint = exploreCategoryEndpoints[key] ?? exploreCategoryEndpoints[key.lowercased()]
        guard let endpoint = matchedEndpoint else { throw MusicProviderError.unsupported }
        let initial = try await client.browse(endpoint.browseID, params: endpoint.params, ttl: 60)
        var browseBody: [String: Any] = ["browseId": endpoint.browseID]
        if let p = endpoint.params { browseBody["params"] = p }
        let target = max(0, offset) + max(1, limit)
        let (items, more) = try await client.collect(
            path: "browse",
            initial: initial,
            browseBody: browseBody,
            target: target,
            key: { (item: ProviderPlaylist) in item.reference.pluginData?[YouTubeMusicKeys.handle]?.string ?? String(item.id) }
        ) { d -> ([ProviderPlaylist], String, Bool) in
            let root = (d["contents"] != nil)
                ? (YouTubeMusicParser.first(d["contents"], keys: "sectionListRenderer") ?? (d["contents"] as? [String: Any]))
                : YouTubeMusicParser.shelf(d)
            guard let root else { return ([], "", true) }
            var cursorRoot = root
            if YouTubeMusicParser.token(root).isEmpty {
                let grids = YouTubeMusicParser.findAll(root, keys: ["gridRenderer", "musicPlaylistShelfRenderer", "musicShelfRenderer"])
                if grids.count == 1 { cursorRoot = grids[0] }
            }
            let next = YouTubeMusicParser.token(cursorRoot)
            let bodyToken = (cursorRoot["continuations"] as? [Any])?.isEmpty ?? true
            return (YouTubeMusicParser.parseItems(root).playlists, next, bodyToken)
        }
        let slice = Array(items.dropFirst(max(0, offset)).prefix(limit))
        let mapped = try slice.map { try store.playlist($0) }
        return CategoryPlaylistsPage(playlists: mapped, total: more ? nil : items.count, more: more || offset + slice.count < items.count)
    }

    // MARK: - PlatformLyrics & PlatformComments

    private func fetchAndroidLyricsOptional(browseID: String) async -> [String: Any]? {
        try? await client.browse(browseID, ttl: 120, clientKind: .androidMusic)
    }

    func lyric(for song: ProviderSong) async throws -> LyricResponse {
        let next = try await watchNext(videoID: song.platformHandle, playlistID: nil)
        let browseID = YouTubeMusicParser.watchTabID(next, kind: "LYRICS")
        guard !browseID.isEmpty else {
            return LyricResponse(lrc: nil, tlyric: nil, romalrc: nil, yrc: nil, ytlrc: nil,
                                 yromalrc: nil, lyricUser: nil, transUser: nil, nolyric: true, uncollected: nil)
        }
        // Fetch WEB_REMIX and unauthenticated ANDROID_MUSIC synced lyrics concurrently.
        async let webTask = client.browse(browseID, ttl: 120)
        async let timedTask = fetchAndroidLyricsOptional(browseID: browseID)
        let web = try await webTask
        let timed = await timedTask
        return YouTubeMusicParser.parseLyrics(web: web, timed: timed)
    }

    func comments(for song: ProviderSong, sort: SongCommentSort, offset: Int, before: Double, limit: Int) async throws -> SongCommentsPage {
        let vid = song.platformHandle
        let next = try await watchNext(videoID: vid, playlistID: nil)
        let tabs = YouTubeMusicParser.findAll(next["contents"], keys: ["tabRenderer"])
        let pane = tabs.compactMap { ($0["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any] }
            .first { section in
                YouTubeMusicParser.str(section["targetId"]) == vid
                    || ((section["continuations"] as? [Any])?.first as? [String: Any])?["reloadContinuationData"] != nil
            }
        let reloadCont = (((pane?["continuations"] as? [Any])?.first as? [String: Any])?["reloadContinuationData"] as? [String: Any])?["continuation"] as? String
        guard let reloadCont, !reloadCont.isEmpty else {
            return PlatformCatalogStore.commentsPage([], total: 0, offset: offset)
        }

        var initial = try await client.read(path: "next", body: ["continuation": reloadCont], ttl: 30)
        let header = YouTubeMusicParser.first(initial, keys: "commentsHeaderRenderer")
        let countRun = YouTubeMusicParser.rows((header?["countText"] as? [String: Any])?["runs"]).first
        let totalFromHeader = YouTubeMusicParser.parseCommentCount(YouTubeMusicParser.label(countRun?["text"]))

        if sort == .latest {
            let subMenuItems = YouTubeMusicParser.first(header?["sortMenu"], keys: "sortFilterSubMenuRenderer")
                .flatMap { YouTubeMusicParser.rows($0["subMenuItems"]) } ?? []
            if subMenuItems.count > 1 {
                let option = subMenuItems[1]
                let newestToken = YouTubeMusicParser.str(
                    ((option["continuation"] as? [String: Any])?["reloadContinuationData"] as? [String: Any])?["continuation"]
                    ?? ((option["serviceEndpoint"] as? [String: Any])?["continuationCommand"] as? [String: Any])?["token"]
                )
                if !newestToken.isEmpty {
                    initial = try await client.read(path: "next", body: ["continuation": newestToken], ttl: 30)
                }
            }
        }

        let target = max(0, offset) + max(1, limit)
        let (allComments, more) = try await client.collect(path: "next", initial: initial, target: target, key: { String($0.id) }) { d in
            let parsed = YouTubeMusicParser.parseCommentThreads(d)
            return (parsed.comments, parsed.next, true)
        }
        let slice = Array(allComments.dropFirst(max(0, offset)).prefix(limit))
        let total = totalFromHeader ?? (more ? offset + slice.count + limit : allComments.count)
        return PlatformCatalogStore.commentsPage(slice, total: total, offset: offset)
    }
}
