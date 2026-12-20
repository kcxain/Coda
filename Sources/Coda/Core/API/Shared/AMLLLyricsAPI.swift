// AMLL TTML DB (https://github.com/amll-dev/amll-ttml-db, CC0-1.0): curated
// word-timed TTML lyrics keyed by NetEase, QQ Music, Apple Music and Spotify
// ids. The request profile follows MeloX's AMLLLyricsClient; see
// ThirdPartyNotices/AMLL-TTML-DB.md.
import Foundation

enum AMLLLyricsAPI {
    /// Folders of the database, each named by one platform's song id.
    enum Folder: String, CaseIterable {
        case ncm = "ncm-lyrics", qq = "qq-lyrics", appleMusic = "am-lyrics", spotify = "spotify-lyrics"
    }

    /// The AMLL lyrics site mirrors the platform folders and is reachable
    /// without GitHub; jsDelivr and raw GitHub serve the repository itself.
    static let fileBases = [
        "https://amlldb.bikonoo.com/",
        "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/",
        "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/",
    ]

    private static let bracketStripRegex = try! NSRegularExpression(pattern: #"[\(（\[【][^\)）\]】]*[\)）\]】]"#)

    static func candidates(for track: Track) async throws -> [LyricsCandidate] {
        try Task.checkCancellation()
        let lookup = await AMLLLyricsIndex.shared.lookup()
        try Task.checkCancellation()

        let neteaseID = track.provider == .netease && track.id > 0 ? String(track.id) : nil
        let qqMid: String? = {
            if let mid = track.platformSong?.qq?.mid, !mid.isEmpty { return mid }
            guard track.provider == .qq, let song = track.platformSong else { return nil }
            let raw = song.reference.pluginData?["qqMid"]?.string ?? song.platformHandle
            return raw.isEmpty ? nil : raw
        }()

        guard let lookup else {
            // Without the index, try direct platform folder lookup by NetEase ID or QQ MID.
            if let neteaseID,
               let ttml = try await file(folder: .ncm, id: neteaseID),
               let candidate = candidate(ttml: ttml, id: neteaseID, track: track, matchedByID: true) {
                return [candidate]
            }
            if let qqMid,
               let ttml = try await file(folder: .qq, id: qqMid),
               let candidate = candidate(ttml: ttml, id: qqMid, track: track, matchedByID: true) {
                return [candidate]
            }
            return []
        }

        // The track's own id in this database names its recording (O(1) lookup).
        if let own = lookup.entry(ncmID: neteaseID, qqMid: qqMid) {
            let path = neteaseID.flatMap { own.ncmMusicIDs.contains($0) ? Folder.ncm.rawValue + "/\($0).ttml" : nil }
                ?? qqMid.map { Folder.qq.rawValue + "/\($0).ttml" } ?? own.path
            if let ttml = try await file(path: path),
               let candidate = candidate(ttml: ttml, id: own.key, track: track, matchedByID: true) {
                return [candidate]
            }
        }

        // Otherwise narrow via O(1) normalized title buckets before scoring metadata.
        let pool = lookup.titleCandidates(for: track)
        guard !pool.isEmpty else { return [] }
        let matches = await AlternativeLyricsAPI.rankedHits(pool, track: track) { entry in
            (entry.musicNames.first ?? "", entry.artists, entry.album, nil)
        }
        let topMatches = Array(matches.prefix(2))
        guard !topMatches.isEmpty else { return [] }
        let results = await withTaskGroup(of: (Int, LyricsCandidate?).self) { group in
            for (idx, entry) in topMatches.enumerated() {
                group.addTask {
                    guard !Task.isCancelled,
                          let ttml = try? await file(path: entry.path),
                          let cand = candidate(ttml: ttml, id: entry.key, track: track, matchedByID: false) else {
                        return (idx, nil)
                    }
                    return (idx, cand)
                }
            }
            var indexed: [(Int, LyricsCandidate)] = []
            for await (idx, cand) in group {
                if let cand { indexed.append((idx, cand)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        return results
    }

    private static func candidate(ttml: String, id: String, track: Track, matchedByID: Bool) -> LyricsCandidate? {
        guard let root = TTMLDocument.parse(ttml), let response = try? response(root: root, source: ttml) else { return nil }
        let metadata = TTMLDocument.metadata(in: root)
        let title = metadata["musicName"]?.first ?? track.name
        let artists = metadata["artists"] ?? []
        let album = metadata["album"]?.first
        let duration = root.descendants { $0.localName == "body" }.first
            .flatMap { TTMLLyricParser.parseTime($0.attribute("dur")) }
        if matchedByID {
            // A few files carry another song's metadata under a correct-looking
            // id; never let one win automatic priority.
            guard idMatchAgrees(title: metadata["musicName"]?.first, artists: artists, track: track) else { return nil }
            return LyricsCandidate(source: .amll, id: id, title: track.name, artists: track.artists.map(\.name),
                                   album: track.album.name, duration: track.duration, response: response, matchedByID: true)
        }
        let candidate = LyricsCandidate(source: .amll, id: id, title: title, artists: artists.isEmpty ? [""] : artists,
                                        album: album, duration: duration, response: response)
        return LyricsMatching.score(candidate, for: track) == nil ? nil : candidate
    }

    /// Documents without names come from old AMLL versions; the id is the
    /// only signal. With names, the title or an artist has to agree.
    static func idMatchAgrees(title: String?, artists: [String], track: Track) -> Bool {
        func key(_ text: String) -> String {
            let range = NSRange(text.startIndex..., in: text)
            return RecordingMatcher.normalized(bracketStripRegex.stringByReplacingMatches(in: text, range: range, withTemplate: ""))
        }
        func rough(_ lhs: String, _ rhs: String) -> Bool {
            !lhs.isEmpty && !rhs.isEmpty && (lhs == rhs || lhs.contains(rhs) || rhs.contains(lhs))
        }
        let names = artists.flatMap(RecordingMatcher.credits(in:)).map(key)
        guard title != nil || !names.isEmpty else { return true }
        let titleAgrees = title.map { title in
            rough(RecordingMatcher.normalized(title), RecordingMatcher.normalized(track.name))
                || rough(key(title), key(track.name))
                || (track.alias + track.transNames).contains { rough(key(title), key($0)) }
        } ?? false
        let own = track.artists.map { key($0.name) }
        let artistAgrees = names.isEmpty || own.isEmpty
            || names.contains { name in own.contains { rough(name, $0) } }
        if title == nil { return artistAgrees }
        if names.isEmpty { return titleAgrees }
        return titleAgrees || artistAgrees
    }

    static func response(ttml: String) throws -> LyricResponse {
        guard let root = TTMLDocument.parse(ttml) else { throw AlternativeLyricsAPI.Failure.invalidResponse }
        return try response(root: root, source: ttml)
    }

    /// Keeps the TTML for the timeline parser and derives LRC/YRC text for
    /// consumers that read raw lyrics (sidecars, translations, matching).
    private static func response(root: TTMLNode, source: String) throws -> LyricResponse {
        let lines = TTMLLyricParser.parse(root: root)
        guard !lines.isEmpty else { throw AlternativeLyricsAPI.Failure.noMatch }
        func stamp(_ time: TimeInterval) -> String {
            let milliseconds = max(0, Int((time * 1000).rounded()))
            return String(format: "[%02d:%02d.%03d]", milliseconds / 60000, milliseconds / 1000 % 60, milliseconds % 1000)
        }
        func ms(_ time: TimeInterval) -> Int { max(0, Int((time * 1000).rounded())) }
        let lrc = lines.map { stamp($0.time) + $0.text }.joined(separator: "\n")
        let yrc = lines.filter(\.isSyllableSynced).map { line in
            let words = line.syllables.map { "(\(ms($0.startTime)),\(ms($0.endTime) - ms($0.startTime)),0)\($0.text)" }
            return "[\(ms(line.time)),\(ms(line.duration ?? 0))]" + words.joined()
        }.joined(separator: "\n")
        let translation = lines.compactMap { line in line.translation.map { stamp(line.time) + $0 } }
        let romanization = lines.compactMap { line in line.romanization.map { stamp(line.time) + $0 } }
        let author = TTMLDocument.metadata(in: root)["ttmlAuthorGithubLogin"]?.joined(separator: "、")
        var response = LyricResponse(
            lrc: .init(lyric: lrc),
            tlyric: translation.isEmpty ? nil : .init(lyric: translation.joined(separator: "\n")),
            romalrc: romanization.isEmpty ? nil : .init(lyric: romanization.joined(separator: "\n")),
            yrc: yrc.isEmpty ? nil : .init(lyric: yrc), ytlrc: nil, yromalrc: nil,
            lyricUser: author.map { LyricContributor(nickname: $0) }, transUser: nil, nolyric: nil, uncollected: nil)
        response.ttml = .init(lyric: source)
        return response
    }

    static func file(folder: Folder, id: String, bases: [String] = fileBases) async throws -> String? {
        try await file(path: "\(folder.rawValue)/\(id).ttml", bases: bases)
    }

    private static func fetchMirror(base: String, encodedPath: String) async -> String? {
        guard let url = URL(string: base + encodedPath) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.setValue("Coda/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/ttml+xml, application/xml;q=0.9, text/xml;q=0.8", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              !Task.isCancelled,
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8), text.contains("<tt") else { return nil }
        return text
    }

    /// Races mirrors in parallel; the first mirror returning a valid TTML document wins.
    static func file(path: String, bases: [String] = fileBases) async throws -> String? {
        try Task.checkCancellation()
        guard !bases.isEmpty,
              let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        if bases.count == 1 {
            let text = await fetchMirror(base: bases[0], encodedPath: encoded)
            try Task.checkCancellation()
            return text
        }
        let winner = await withTaskGroup(of: String?.self, returning: String?.self) { group in
            for base in bases {
                group.addTask { await fetchMirror(base: base, encodedPath: encoded) }
            }
            while let result = await group.next() {
                if let text = result {
                    group.cancelAll()
                    return text
                }
            }
            return nil
        }
        try Task.checkCancellation()
        return winner
    }
}

/// One submission listed in the database's `metadata/raw-lyrics-index.jsonl`.
struct AMLLLyricsIndexEntry: Hashable, Sendable {
    let musicNames: [String]
    let artists: [String]
    let album: String?
    let ncmMusicIDs: [String]
    let qqMusicIDs: [String]
    let appleMusicIDs: [String]
    let spotifyIDs: [String]
    let rawLyricFile: String

    /// The platform folder holds the latest reviewed version of a song; the
    /// raw file is only that one submission.
    var path: String {
        if let id = ncmMusicIDs.first { return "\(AMLLLyricsAPI.Folder.ncm.rawValue)/\(id).ttml" }
        if let id = qqMusicIDs.first { return "\(AMLLLyricsAPI.Folder.qq.rawValue)/\(id).ttml" }
        if let id = appleMusicIDs.first { return "\(AMLLLyricsAPI.Folder.appleMusic.rawValue)/\(id).ttml" }
        if let id = spotifyIDs.first { return "\(AMLLLyricsAPI.Folder.spotify.rawValue)/\(id).ttml" }
        return "raw-lyrics/\(rawLyricFile)"
    }

    var key: String { ncmMusicIDs.first ?? qqMusicIDs.first ?? appleMusicIDs.first ?? spotifyIDs.first ?? rawLyricFile }

    init?(json: [String: Any]) {
        guard let file = json["rawLyricFile"] as? String, !file.isEmpty,
              let pairs = json["metadata"] as? [[Any]] else { return nil }
        var values: [String: [String]] = [:]
        for pair in pairs where pair.count == 2 {
            guard let key = pair[0] as? String, let list = pair[1] as? [String] else { continue }
            values[key] = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        musicNames = values["musicName"] ?? []
        artists = values["artists"] ?? []
        album = values["album"]?.first
        ncmMusicIDs = values["ncmMusicId"] ?? []
        qqMusicIDs = values["qqMusicId"] ?? []
        appleMusicIDs = values["appleMusicId"] ?? []
        spotifyIDs = values["spotifyId"] ?? []
        rawLyricFile = file
    }

    /// Later lines are resubmissions; only the newest per song is kept.
    static func parse(jsonl: String) -> [AMLLLyricsIndexEntry] {
        var entries: [AMLLLyricsIndexEntry] = []
        var positionByKey: [String: Int] = [:]
        for line in jsonl.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entry = AMLLLyricsIndexEntry(json: json), !entry.musicNames.isEmpty else { continue }
            if let position = positionByKey[entry.key] {
                entries[position] = entry
            } else {
                positionByKey[entry.key] = entries.count
                entries.append(entry)
            }
        }
        return entries
    }
}

/// Pre-indexed O(1) lookup tables built once per AMLL index load.
struct AMLLLyricsLookup: Sendable {
    let entries: [AMLLLyricsIndexEntry]
    let byNcmID: [String: Int]
    let byQQMid: [String: Int]
    let byTitleToken: [String: [Int]]

    init(entries: [AMLLLyricsIndexEntry]) {
        self.entries = entries
        var ncm: [String: Int] = [:]
        var qq: [String: Int] = [:]
        var titles: [String: [Int]] = [:]
        ncm.reserveCapacity(entries.count)
        qq.reserveCapacity(entries.count / 2)
        titles.reserveCapacity(entries.count)
        for (idx, entry) in entries.enumerated() {
            for id in entry.ncmMusicIDs where ncm[id] == nil { ncm[id] = idx }
            for id in entry.qqMusicIDs where qq[id] == nil { qq[id] = idx }
            if let primary = entry.musicNames.first, !primary.isEmpty {
                for key in RecordingTitle(primary).names() {
                    titles[key, default: []].append(idx)
                }
            }
        }
        self.byNcmID = ncm
        self.byQQMid = qq
        self.byTitleToken = titles
    }

    func entry(ncmID: String?, qqMid: String?) -> AMLLLyricsIndexEntry? {
        if let ncmID, let idx = byNcmID[ncmID] { return entries[idx] }
        if let qqMid, let idx = byQQMid[qqMid] { return entries[idx] }
        return nil
    }

    func titleCandidates(for track: Track) -> [AMLLLyricsIndexEntry] {
        let target = RecordingTarget(track: track)
        var seen = Set<Int>()
        var result: [AMLLLyricsIndexEntry] = []
        for name in target.names {
            guard let indices = byTitleToken[name] else { continue }
            for idx in indices where seen.insert(idx).inserted {
                result.append(entries[idx])
            }
        }
        return result
    }
}

/// The index is a few megabytes; it is refreshed at most daily and kept on
/// disk, and a stale copy still serves when the network fails.
actor AMLLLyricsIndex {
    static let shared: AMLLLyricsIndex = {
        let index = AMLLLyricsIndex()
        #if os(macOS)
        Task { @MainActor in
            IdleMemoryEviction.install(hiddenDelay: .seconds(20)) {
                Task { await index.evictMemoryCache() }
            }
        }
        #endif
        return index
    }()

    static let urls = [
        "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/metadata/raw-lyrics-index.jsonl",
        "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/metadata/raw-lyrics-index.jsonl",
    ]
    private static let maxAge: TimeInterval = 24 * 3600
    private static let retryDelay: TimeInterval = 10 * 60

    private var cached: (lookup: AMLLLyricsLookup, date: Date)?
    private var loading: Task<AMLLLyricsLookup?, Never>?
    private var lastFailure: Date?

    func evictMemoryCache() {
        cached = nil
    }

    private var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AMLL", isDirectory: true)
            .appendingPathComponent("raw-lyrics-index.jsonl")
    }

    func entries() async -> [AMLLLyricsIndexEntry]? {
        await lookup()?.entries
    }

    func lookup() async -> AMLLLyricsLookup? {
        if cached == nil, let disk = readDisk() { cached = disk }
        if let cached, Date().timeIntervalSince(cached.date) < Self.maxAge { return cached.lookup }
        if let lastFailure, Date().timeIntervalSince(lastFailure) < Self.retryDelay { return cached?.lookup }
        if loading == nil {
            loading = Task { await Self.download() }
        }
        let downloaded = await loading?.value
        loading = nil
        guard let downloaded else {
            lastFailure = Date()
            return cached?.lookup
        }
        return downloaded
    }

    private func store(_ text: String) -> AMLLLyricsLookup? {
        let entries = AMLLLyricsIndexEntry.parse(jsonl: text)
        guard !entries.isEmpty else { return nil }
        let built = AMLLLyricsLookup(entries: entries)
        cached = (built, Date())
        if let fileURL {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: fileURL, options: .atomic)
        }
        return built
    }

    private func readDisk() -> (lookup: AMLLLyricsLookup, date: Date)? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let date = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        else { return nil }
        let entries = AMLLLyricsIndexEntry.parse(jsonl: String(decoding: data, as: UTF8.self))
        return entries.isEmpty ? nil : (AMLLLyricsLookup(entries: entries), date)
    }

    private static func download() async -> AMLLLyricsLookup? {
        for link in urls {
            guard let url = URL(string: link) else { continue }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.httpShouldHandleCookies = false
            request.setValue("Coda/1.0", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { continue }
            if let built = await shared.store(String(decoding: data, as: UTF8.self)) { return built }
        }
        return nil
    }
}
