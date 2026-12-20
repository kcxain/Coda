import Foundation

/// Why a track cannot play, in words the listener can act on.
struct PlaybackFailure: Equatable, Sendable {
    /// The track's own platform, named in front of its answer.
    var platform: String?
    /// What the track's own platform answered.
    var official: String?
    /// Why nothing was asked, or what happened when no source answered.
    var reason: String?
    var sources: [AudioSourceResolver.Failure] = []

    /// The song and each thing that was tried, one per line.
    func message(for track: Track) -> String {
        ([String(localized: "《\(track.name)》无法播放")] + lines).joined(separator: "\n")
    }

    var lines: [String] {
        var lines: [String] = []
        if let official { lines.append(platform.map { Self.line($0, official) } ?? official) }
        if let reason { lines.append(reason) }
        if let custom = sources.first(where: { $0.source.isImported }) {
            lines.append(Self.line(custom.source.displayName, custom.reason))
        }
        // Platforms that failed the same way share a line.
        var grouped: [(reason: String, names: [String])] = []
        for failure in sources where !failure.source.isImported {
            if let index = grouped.firstIndex(where: { $0.reason == failure.reason }) {
                grouped[index].names.append(failure.source.displayName)
            } else {
                grouped.append((failure.reason, [failure.source.displayName]))
            }
        }
        lines += grouped.map { Self.line($0.names.joined(separator: "、"), $0.reason) }
        return lines
    }

    private static func line(_ name: String, _ reason: String) -> String {
        // Platform errors often open with the platform's own name.
        reason.hasPrefix(name) ? reason : "\(name)：\(reason)"
    }

    static func describe(_ error: Error) -> String {
        let error = ConnectivityFailure.unwrapped(error)
        if error is CancellationError { return String(localized: "请求被取消") }
        let value = error as NSError
        guard value.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch value.code {
        case NSURLErrorTimedOut: return String(localized: "连接超时")
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            return String(localized: "没有网络连接")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return String(localized: "找不到服务器（域名解析失败）")
        case NSURLErrorCannotConnectToHost: return String(localized: "无法连接服务器")
        case NSURLErrorNetworkConnectionLost: return String(localized: "网络连接中断")
        case NSURLErrorCancelled: return String(localized: "请求被取消")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid:
            return String(localized: "服务器证书无效")
        case NSURLErrorBadServerResponse: return String(localized: "服务器响应异常")
        default: return value.localizedDescription
        }
    }
}

/// NetEase answers a refused song with a code and the song's fee type.
enum NeteaseRefusal {
    static func describe(code: Int?, fee: Int) -> String {
        switch fee {
        case 1: return String(localized: "VIP 专属，当前账号没有播放权限")
        case 4: return String(localized: "付费专辑，需要购买")
        default: break
        }
        switch code {
        case 404, -110, -105: return String(localized: "无版权或已下架")
        case 301: return String(localized: "需要登录")
        case let code? where code != 200: return String(localized: "播放请求被拒绝（\(code)）")
        default: return String(localized: "没有返回播放地址")
        }
    }
}

/// The one way every platform's track turns into something playable, on both
/// iOS and macOS. Races all enabled native platforms (the track's own among
/// them), each asked for the expected tier. The platform's preview comes last.
/// Every source that fails leaves a reason.
@MainActor
enum PlaybackSourceResolver {
    struct Official {
        var data: SongURLData?
        var error: Error?

        var isConnectivityFailure: Bool { error.map(ConnectivityFailure.matches) ?? false }
    }

    struct Resolution {
        var url: URL?
        /// The platform's answer, when its stream is the one to play.
        var data: SongURLData?
        var external: ResolvedAudioSource?
        var attemptedSources: Set<AudioSourceID> = []
        var failure: PlaybackFailure
        /// The platform's answer, when it was asked: callers that resolve
        /// again reuse it instead of asking twice.
        var official: Official?

        var isTrial: Bool { external == nil && data?.freeTrialInfo != nil }
    }

    /// The failure shown when no source gave an address.
    static let noSourceFailure = PlaybackFailure(reason: String(localized: "没有可用的音源"))

    /// Once every platform has answered and the best falls short of the
    /// expected tier, how long the custom sources still have to beat it,
    /// rather than the rest of the race's window.
    static let catchUp: TimeInterval = 2.5

    /// Asks the track's own platform.
    static func official(_ track: Track) async -> Official {
        let settings = SettingsManager.shared
        let preferredQuality = settings.preferredPlaybackQuality
        let alwaysHighest = settings.alwaysHighestAudioQuality
        let wantsSpatial = settings.preferSpatialAudio
            && preferredQuality != .sky
            && track.provider != .bilibili
            && track.provider != .youtubeMusic
        do {
            // When spatial is preferred on a spatial-capable platform, fire the
            // spatial probe and the regular preferred-tier request concurrently
            // so a missing spatial mix never pays a second serial RTT.
            if wantsSpatial {
                let trackID = track.id
                let preferredTask = Task {
                    try await MusicLibrary.preferredSongURL(
                        id: trackID, quality: preferredQuality, alwaysHighest: alwaysHighest)
                }
                let spatial = try? await MusicLibrary.preferredSongURL(
                    id: trackID, quality: .sky, alwaysHighest: false)
                if let spatial, spatial.resolvedAudioQuality == .sky,
                   spatial.freeTrialInfo == nil, spatial.url?.isEmpty == false {
                    preferredTask.cancel()
                    return Official(data: spatial)
                }
                return Official(data: try await preferredTask.value)
            }
            return Official(data: try await MusicLibrary.preferredSongURL(
                id: track.id, quality: preferredQuality,
                alwaysHighest: alwaysHighest))
        } catch {
            return Official(error: error)
        }
    }

    /// - Parameter official: the platform's answer when the caller already has
    ///   it; pass a failed one to go straight to the other sources.
    ///
    /// Asks every enabled native platform at once, the track's own among them.
    /// The first answer serving the expected tier plays (`QualityRace`).
    static func resolve(_ track: Track, official known: Official? = nil,
                        excluding excluded: Set<AudioSourceID> = [],
                        purpose: AudioSourceResolver.Purpose = .playback) async -> Resolution {
        let goal = QualityRace.Goal.current
        let wanted = goal.wanted
        let start = Date()
        PlaybackDiagnostics.note("resolve start \(PlaybackDiagnostics.name(track)) wanted=\(wanted.rawValue)"
            + "\(goal.strict ? " strict" : "")\(goal.spatial ? " spatial" : "") "
            + "excluded=\(excluded.map(\.rawValue).sorted()) known=\(known.map { $0.error == nil ? "ok" : "failed" } ?? "none") "
            + "purpose=\(purpose == .playback ? "playback" : "prefetch")")
        var resolution = await resolveRace(track, official: known, excluding: excluded, purpose: purpose, goal: goal)
        // A platform's own encrypted file (e.g. QQ Music's mflac): QMC and
        // fast-start streams decrypt on the fly.
        if resolution.external == nil, let officialURL = resolution.url, ContentDecryption.isEncrypted(officialURL) {
            do {
                resolution.url = try await ContentDecryption.prepareForPlayback(officialURL)
            } catch {
                let reason = PlaybackFailure.describe(error)
                PlaybackDiagnostics.note("  official decrypt failed: \(reason)")
                resolution.failure.official = reason
                resolution.url = nil
                resolution.data = nil
                if !Task.isCancelled {
                    var nextExcluded = excluded
                    if let ownID = AudioSourceID(platform: track.provider) { nextExcluded.insert(ownID) }
                    let retry = await resolveRace(track, official: Official(error: error),
                                                  excluding: nextExcluded,
                                                  purpose: purpose, goal: goal)
                    resolution.failure.sources += retry.failure.sources
                    resolution.attemptedSources.formUnion(retry.attemptedSources)
                    if let external = retry.external {
                        if ContentDecryption.isEncrypted(external.url) {
                            if let playable = try? await external.playable() {
                                resolution.external = playable
                                resolution.url = playable.url
                            }
                        } else {
                            resolution.external = external
                            resolution.url = external.url
                        }
                    }
                }
            }
        }
        if let external = resolution.external, ContentDecryption.isEncrypted(external.url) {
            do {
                let playable = try await external.playable()
                resolution.external = playable
                resolution.url = playable.url
            } catch {
                let reason = PlaybackFailure.describe(error)
                PlaybackDiagnostics.note("  decrypt failed: \(reason)")
                resolution.failure.sources.append(.init(source: external.id, reason: reason))
                resolution.external = nil
                resolution.url = nil
                resolution.data = nil
            }
        }
        let chosen: String
        if let external = resolution.external {
            chosen = "\(external.id.rawValue) \(external.quality?.rawValue ?? "?")"
        } else if resolution.url != nil {
            chosen = resolution.isTrial ? "official trial" : "official \(resolution.data?.level ?? "?")"
        } else {
            chosen = "none"
        }
        PlaybackDiagnostics.note("resolve end \(track.id) -> \(chosen) in \(String(format: "%.1f", Date().timeIntervalSince(start)))s "
            + "attempted=\(resolution.attemptedSources.map(\.rawValue).sorted()) failures=\(resolution.failure.lines)")
        return resolution
    }

    private enum Candidate: @unchecked Sendable {
        case official(Official)
        case other(AudioSourceID, AudioSourceStream)

        /// An encrypted file plays only once it is downloaded whole.
        var isSlow: Bool {
            switch self {
            case .official(let value):
                return value.data?.url.flatMap(URL.init(string:)).map(ContentDecryption.requiresWholeFileDecryption) ?? false
            case .other(_, let stream):
                return ContentDecryption.requiresWholeFileDecryption(stream.url)
            }
        }
    }

    /// Every enabled native platform (the track's own among them) in one race,
    /// all started at once, each asked for the expected tier: the first answer
    /// serving it plays; failing that, the best answer once all have answered
    /// or the race's deadline has passed. The platform's preview plays only
    /// when nothing has a full stream.
    ///
    /// The track's own platform is asked only while it is enabled, unless the
    /// caller already has its answer (`known`).
    private static func resolveRace(_ track: Track, official known: Official?, excluding excluded: Set<AudioSourceID>,
                                    purpose: AudioSourceResolver.Purpose, goal: QualityRace.Goal) async -> Resolution {
        let wanted = goal.wanted
        let query = AudioSourceQuery(track: track)
        let box = TrackBox(track)
        let others = await AudioSourceResolver.platformCandidates(query, excluding: excluded, purpose: purpose)
        let enabled = await AudioSourceResolver.enabledPlatforms()
        let asksOwn = known != nil || (AudioSourceID(platform: track.provider).map(excluded.contains) != true
            && enabled.contains(track.provider))
        let deadline = QualityRace.Deadline(after: goal.spatial ? QualityRace.spatialWindow : QualityRace.window)
        let officialEntries: [@Sendable () async -> QualityRace.Answer<Candidate>] = asksOwn ? [{
            let official: Official
            if let known { official = known } else { official = await Self.official(box.track) }
            let answer: QualityRace.Answer<Candidate> = await MainActor.run {
                let url = official.data?.url.flatMap { box.track.playbackURL($0) }
                guard url != nil, official.data?.freeTrialInfo == nil else {
                    return .failed(reason(official, url: url, track: box.track) ?? "", .official(official))
                }
                let data = official.data
                let served = (data?.resolvedAudioQuality?.rawValue ?? data?.level).flatMap(AudioQuality.init(rawValue:))
                return .found(.official(official), served)
            }
            // Once the track's own platform already returned a playable stream, never stall
            // playback 3–6 seconds waiting for other platforms to search and fail.
            if case .found(_, let served) = answer {
                let provider = box.track.provider
                let instant: Bool = {
                    if provider == .bilibili { return true }
                    guard let served else { return false }
                    if DownloadSourceSearch.rank(served) >= DownloadSourceSearch.rank(.lossless) { return true }
                    if (provider == .qq || provider == .youtubeMusic),
                       DownloadSourceSearch.rank(served) >= DownloadSourceSearch.rank(.exhigh) {
                        return true
                    }
                    return false
                }()
                if instant {
                    deadline.pull(to: ContinuousClock.now)
                } else {
                    deadline.pull(to: ContinuousClock.now + .milliseconds(600))
                }
            }
            return answer
        }] : []
        let otherEntries: [@Sendable () async -> QualityRace.Answer<Candidate>] = others.map { source in
            {
                switch await AudioSourceResolver.attempt(source, query: query, quality: wanted,
                                                         timeout: AudioSourceResolver.timeout(for: source.id)) {
                case .found(let stream): return .found(.other(source.id, stream), stream.quality)
                case .failed(let reason): return .failed(reason, nil)
                }
            }
        }
        let platformCount = officialEntries.count + others.count
        guard platformCount > 0 else {
            return Resolution(failure: noSourceFailure)
        }
        let raceStart = Date()
        let ids: [AudioSourceID?] = (asksOwn ? [nil] : []) + others.map(\.id)
        let names = ids.map { $0?.rawValue ?? "official" }
        let entries = officialEntries + otherEntries
        let timed: [@Sendable () async -> QualityRace.Answer<Candidate>] = zip(names, entries).map { name, entry in
            {
                let answer = await entry()
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(raceStart))
                switch answer {
                case .found(_, let quality): PlaybackDiagnostics.note("  \(name) found \(quality?.rawValue ?? "?") at \(elapsed)s")
                case .failed(let reason, _): PlaybackDiagnostics.note("  \(name) failed at \(elapsed)s: \(reason)")
                }
                return answer
            }
        }
        let (winner, answers) = await QualityRace.run(
            timed, goal: goal, deadline: deadline,
            catchUp: platformCount > 0 ? (platformCount, catchUp) : nil, isSlow: { $0.isSlow })
        PlaybackDiagnostics.note("  race winner=\(winner.map { names[$0] } ?? "none") unanswered=\(answers.indices.filter { answers[$0] == nil }.map { names[$0] })")

        // The race may end before the platform answers; then it was not asked.
        var answered = known
        if asksOwn, case .found(.official(let value), _)? = answers[0] { answered = value }
        if asksOwn, case .failed(_, .official(let value)?)? = answers[0] { answered = value }
        let official = answered ?? Official()
        let url = official.data?.url.flatMap { track.playbackURL($0) }
        var failure = PlaybackFailure(platform: platformName(track),
                                      official: answered.flatMap { reason($0, url: url, track: track) })
        // Only sources that failed, and the one that plays, count as tried: a
        // source that answered but lost the race is still there if the
        // winner's stream will not play.
        var attempted = Set<AudioSourceID>()
        for (index, id) in ids.enumerated() {
            guard let id, case .failed(let reason, _)? = answers[index] else { continue }
            attempted.insert(id)
            failure.sources.append(.init(source: id, reason: reason))
        }
        switch winner.flatMap({ answers[$0] }) {
        case .found(.official, _)?:
            return Resolution(url: url, data: official.data, attemptedSources: attempted, failure: failure, official: answered)
        case .found(.other(let id, let stream), _)?:
            attempted.insert(id)
            return Resolution(url: stream.url, external: ResolvedAudioSource(id: id, stream: stream),
                              attemptedSources: attempted, failure: failure, official: answered)
        default:
            break
        }
        // None has a full stream: the platform's preview, if it gave one.
        return Resolution(url: url, data: url == nil ? nil : official.data,
                          attemptedSources: attempted, failure: failure, official: answered)
    }

    private final class TrackBox: @unchecked Sendable {
        let track: Track
        init(_ track: Track) { self.track = track }
    }

    static func platformName(_ track: Track) -> String {
        (track.platformSong.flatMap { MusicProvider(rawValue: $0.source.rawValue) } ?? .netease).name
    }

    private static func reason(_ official: Official, url: URL?, track: Track) -> String? {
        if let error = official.error { return PlaybackFailure.describe(error) }
        if official.data?.freeTrialInfo != nil { return String(localized: "仅提供试听片段") }
        guard url == nil else { return nil }
        if let reason = track.playability(privilege: nil, isLoggedIn: AccountStore.shared.isLoggedIn,
                                          vipType: AccountStore.shared.vipType).reason { return reason }
        if track.platformSong == nil {
            return NeteaseRefusal.describe(code: official.data?.code, fee: official.data?.fee ?? 0)
        }
        return String(localized: "没有返回播放地址")
    }
}
