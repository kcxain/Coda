import Foundation

/// Quality tier ordering shared across playback resolution, caching, and UI pickers.
enum DownloadSourceSearch {
    /// Comparable tiers, in the slider's order. The spatial mix and the
    /// effect tier sit with the master tier: none is better than the others.
    nonisolated static func rank(_ quality: AudioQuality) -> Int {
        switch quality {
        case .standard: return 0
        case .higher: return 1
        case .exhigh: return 2
        case .lossless: return 3
        case .hires: return 4
        case .jyeffect, .sky, .jymaster: return 5
        }
    }
}

/// Resolves an offline download stream directly through the registered native platforms.
enum NativeAudioDownload {
    static let source = "native"

    enum Failure: LocalizedError {
        case noSource
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .noSource: return String(localized: "没有可用的音源")
            case .unsupportedFormat: return String(localized: "音源返回的音频格式不支持下载")
            }
        }
    }

    private static let probeSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    static func resource(track: Track, level: String, accountScope: String) async throws -> OfflineAudioResource {
        guard track.id != 0, track.duration > 0 else { throw OfflineAudioError.unavailable }
        let wanted = AudioQuality(rawValue: level) ?? .exhigh
        let resolved = try await resolveStream(track: track, wanted: wanted)
        return try await buildResource(track: track, url: resolved.url, reported: resolved.quality, wanted: wanted,
                                       accountScope: accountScope)
    }

    private static func resolveStream(track: Track, wanted: AudioQuality) async throws -> (url: URL, quality: AudioQuality?) {
        // Ask the track's own platform first at the requested tier.
        if let data = try? await MusicLibrary.preferredSongURL(id: track.id, quality: wanted, alwaysHighest: false),
           data.freeTrialInfo == nil,
           let raw = data.url,
           let url = track.playbackURL(raw) {
            let served = (data.resolvedAudioQuality?.rawValue ?? data.level).flatMap(AudioQuality.init(rawValue:))
            return (url, served)
        }
        // Otherwise try other enabled native platforms in priority order.
        let query = AudioSourceQuery(track: track)
        let candidates = await AudioSourceResolver.platformCandidates(query, excluding: [], purpose: .playback)
        var lastReason: String?
        for candidate in candidates {
            try Task.checkCancellation()
            switch await AudioSourceResolver.attempt(candidate, query: query, quality: wanted,
                                                     timeout: AudioSourceResolver.timeout(for: candidate.id)) {
            case .found(let stream):
                return (stream.url, stream.quality)
            case .failed(let reason):
                lastReason = reason
            }
        }
        if let lastReason { throw AudioSourceMiss.noStream(lastReason) }
        throw Failure.noSource
    }

    private static func buildResource(track: Track, url: URL, reported: AudioQuality?, wanted: AudioQuality,
                                      accountScope: String) async throws -> OfflineAudioResource {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw OfflineAudioError.invalidResource
        }
        let keyed = try await ContentDecryption.findKey(url)
        let resolvedURL = keyed?.url ?? url
        let probe = try await probeDownload(resolvedURL, decryptor: keyed?.decryptor)
        guard let format = format(header: probe.header) ?? formatFromExtension(resolvedURL) else {
            throw Failure.unsupportedFormat
        }
        let measured = servedQuality(header: probe.header, format: format, byteCount: probe.byteCount, duration: track.duration)
        let served = reported ?? measured ?? wanted
        let identity = OfflineAudioIdentity(accountScope: accountScope, trackID: track.id, source: source,
                                            quality: served.rawValue, format: format, contentMD5: "")
        let descriptor = OfflineAudioDescriptor(identity: identity, byteCount: probe.byteCount, duration: track.duration)
        try descriptor.validate()
        return OfflineAudioResource(descriptor: descriptor, url: resolvedURL)
    }

    private static func probeDownload(_ url: URL, decryptor: QMCDecryptor?) async throws -> (header: Data, byteCount: Int64) {
        let plainURL = ContentDecryption.remote(url)
        var request = URLRequest(url: plainURL)
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(EncryptedAudio.userAgent, forHTTPHeaderField: "User-Agent")
        for (field, value) in EncryptedAudio.downloadHeaders(for: plainURL) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, response) = try await probeSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
            throw OfflineAudioError.invalidResponse
        }
        let totalBytes: Int64
        if http.statusCode == 206,
           let total = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) }),
           total > 0 {
            totalBytes = total
        } else if http.expectedContentLength > 0 {
            totalBytes = http.expectedContentLength
        } else {
            totalBytes = Int64(data.count)
        }
        let header = decryptor?.decrypt(data, offset: 0) ?? data
        return (header, totalBytes)
    }

    /// The tier a file holds, read from its header or estimated from its size.
    static func servedQuality(header: Data, format: OfflineAudioFormat, byteCount: Int64, duration: TimeInterval) -> AudioQuality? {
        AudioQualityCheck.flacTier(header: header)
            ?? ([.flac, .wav].contains(format) ? .lossless : AudioQualityCheck.lossyTier(
                bitrate: AudioQualityOption.estimatedBitrate(byteCount: Double(byteCount), durationSeconds: duration)))
    }

    /// The stored format, by the file's own bytes.
    static func format(header: Data) -> OfflineAudioFormat? {
        switch AudioContainer.sniff(header) {
        case .flac: return .flac
        case .m4a: return .m4a
        case .mp3: return .mp3
        case .aac: return .aac
        case .ogg: return .ogg
        case .wav: return .wav
        case nil: return nil
        }
    }

    private static func formatFromExtension(_ url: URL) -> OfflineAudioFormat? {
        switch url.pathExtension.lowercased() {
        case "flac": return .flac
        case "m4a", "mp4": return .m4a
        case "mp3": return .mp3
        case "aac": return .aac
        case "ogg": return .ogg
        case "wav": return .wav
        default: return nil
        }
    }
}

/// What the source picker on the player asks for.
enum PlaybackSourceChoice: Equatable, Sendable {
    /// The track's own platform, at a tier.
    case official(AudioQuality)
    /// Another enabled platform's stream of the same song, at a tier.
    case platform(AudioSourceID, AudioQuality)
    /// A downloaded copy on this device, by its record id.
    case downloaded(String)
    /// The song's copy in the playback cache.
    case cached

    static func switchedMessage(external: ResolvedAudioSource?, served: AudioQuality?) -> String {
        let quality = served.map { AudioQualityOption.unifiedTitle(quality: $0) } ?? String(localized: "未知音质")
        guard let external else { return String(localized: "已切换到官方音源（\(quality)）") }
        return String(localized: "已切换到\(external.displayName)（\(quality)）")
    }
}
