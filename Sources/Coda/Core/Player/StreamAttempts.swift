import Foundation

/// The sources already used up for the song that is playing, and how a
/// stream that would not play is retried. The iOS and macOS players share it,
/// so both fall back the same way.
@MainActor
final class StreamAttempts {
    /// How many custom-source streams of one song may fail before the custom
    /// sources are dropped for it. Each script on each platform is a separate
    /// candidate, so a song can have several worth trying.
    nonisolated static let customRetryLimit = 6
    /// A stream that delivers no audio for this long will not play: fail it
    /// and move to the next source instead of waiting for the system's 60 s.
    nonisolated static let noDataTimeout: TimeInterval = 12

    /// Whether a stream that failed can still play once the whole file is
    /// downloaded: the address answered, but the streaming parser could not
    /// read it (an MP4 whose index sits at the end, an odd header). Network
    /// failures and refusals are not: those move on to the next source.
    nonisolated static func playsAsWholeFile(_ error: Error?) -> Bool {
        guard let error else { return false }
        if let error = error as? AudioPlayerError {
            switch error {
            case .streamParseBytesFailure, .codecError: return true
            case .audioSystemError(let system):
                if case .fileStreamError = system { return true }
                return false
            case .dataNotFound, .networkError, .other: return false
            }
        }
        return false
    }

    /// The HTTP status a stream's server refused with, on either player.
    nonisolated static func refusalStatus(_ error: Error?) -> Int? {
        guard let error else { return nil }
        func status(_ network: NetworkError) -> Int? {
            switch network {
            case .badStatus(let code): return code
            case .failure(let inner): return (inner as? NetworkError).flatMap(status)
            default: return nil
            }
        }
        if let error = error as? AudioPlayerError, case .networkError(let network) = error { return status(network) }
        if let error = error as? NetworkError { return status(error) }
        return nil
    }

    /// A refusal that may not repeat: some script servers answer 400 or 5xx
    /// at random. LX Music asks the script once more when a song fails to
    /// play; so does Coda, before ruling the tier out.
    nonisolated static func asksAgain(_ error: Error?) -> Bool {
        guard let code = refusalStatus(error) else { return false }
        return code == 400 || code == 408 || code == 429 || code >= 500
    }

    /// Excluded from the next resolution of this song.
    private(set) var excluded: Set<AudioSourceID> = []

    /// A new song starts with every source available.
    func reset() {
        excluded = []
    }

    /// A resolution's sources: those that failed and the one about to play.
    func resolved(_ attempted: Set<AudioSourceID>) {
        excluded.formUnion(attempted)
    }

    /// The stream `source` gave would not open or stopped: exclude it for this song.
    func streamFailed(_ source: AudioSourceID, track: Track, error: Error?) async {
        excluded.insert(source)
        PlaybackDiagnostics.note("retry \(track.id) without \(source.rawValue)")
    }
}
