import Foundation
import os.log

/// Persists playback resume positions for long-form tracks (>= 10 minutes)
/// such as concerts, live sets, podcasts, and long Bilibili audio streams.
///
/// Design:
/// - Loaded once into memory at init (~8 KB JSON max, 100-entry LRU), so
///   `position(for:)` is synchronous and 0 ms on track start.
/// - Only tracks with `duration >= 600`s are eligible.
/// - Positions `< 10`s or within the last `15`s of the track clear any saved
///   entry so completed or restarted tracks play from the beginning.
/// - Disk writes are debounced (2s) and performed off `@MainActor`; `flush()`
///   commits synchronously on app termination.
@MainActor
final class LongAudioResumeStore {
    static let shared = LongAudioResumeStore()

    static let minimumDuration: TimeInterval = 600
    static let minimumSavedPosition: TimeInterval = 10
    static let completionTailMargin: TimeInterval = 15
    static let maximumEntries = 100

    struct Entry: Codable, Equatable, Sendable {
        var trackID: Int
        var fallbackKey: String?
        var position: TimeInterval
        var duration: TimeInterval
        var updatedAt: Date
    }

    private nonisolated static let log = Logger(subsystem: "wow.caicai.coda", category: "long-audio-resume")

    private let fileURL: URL?
    private let now: () -> Date
    private let saveDebounce: Duration
    private var entries: [Int: Entry] = [:]
    private var isDirty = false
    private var debounceTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?

    init(fileURL: URL? = CodaDirectories.applicationSupport("Playback").appendingPathComponent("long-audio-resume.json"),
         saveDebounce: Duration = .seconds(2),
         now: @escaping () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.saveDebounce = saveDebounce
        self.now = now
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            for entry in decoded {
                entries[entry.trackID] = entry
            }
            trimToCapacity()
        }
    }

    static func isEligible(duration: TimeInterval) -> Bool {
        duration.isFinite && duration >= minimumDuration
    }

    static func isValidResumePosition(_ position: TimeInterval, duration: TimeInterval) -> Bool {
        isEligible(duration: duration)
            && position.isFinite
            && position >= minimumSavedPosition
            && (duration - position) >= completionTailMargin
    }

    static func fallbackKey(for track: Track) -> String {
        let name = track.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = track.artistNames.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let roundedDuration = Int(track.duration.rounded())
        return "\(track.provider.rawValue)|\(name)|\(artist)|\(roundedDuration)"
    }

    static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    var count: Int { entries.count }

    /// Instant synchronous lookup (0 ms). Checks primary `track.id` first, then
    /// falls back to the stable provider+title+artist+duration key if needed.
    func position(for track: Track, duration overrideDuration: TimeInterval? = nil) -> TimeInterval? {
        let effectiveDuration = max(overrideDuration ?? 0, track.duration)
        return position(trackID: track.id,
                        fallbackKey: Self.fallbackKey(for: track),
                        duration: effectiveDuration)
    }

    func position(trackID: Int, fallbackKey: String? = nil, duration: TimeInterval) -> TimeInterval? {
        guard Self.isEligible(duration: duration) else { return nil }
        let matched: Entry?
        if let direct = entries[trackID] {
            matched = direct
        } else if let fallbackKey, !fallbackKey.isEmpty {
            matched = entries.values.first(where: { $0.fallbackKey == fallbackKey })
        } else {
            matched = nil
        }
        guard let matched, Self.isValidResumePosition(matched.position, duration: duration) else {
            return nil
        }
        return matched.position
    }

    /// Saves or clears the resume point for `track`.
    func record(track: Track, position: TimeInterval, duration overrideDuration: TimeInterval? = nil) {
        let effectiveDuration = max(overrideDuration ?? 0, track.duration)
        record(trackID: track.id,
               fallbackKey: Self.fallbackKey(for: track),
               position: position,
               duration: effectiveDuration)
    }

    func record(trackID: Int, fallbackKey: String? = nil, position: TimeInterval, duration: TimeInterval) {
        guard Self.isEligible(duration: duration) else { return }
        guard Self.isValidResumePosition(position, duration: duration) else {
            clear(trackID: trackID, fallbackKey: fallbackKey)
            return
        }
        if let fallbackKey, !fallbackKey.isEmpty {
            let duplicateIDs = entries.values
                .filter { $0.trackID != trackID && $0.fallbackKey == fallbackKey }
                .map(\.trackID)
            for id in duplicateIDs { entries.removeValue(forKey: id) }
        }
        entries[trackID] = Entry(
            trackID: trackID,
            fallbackKey: fallbackKey,
            position: position,
            duration: duration,
            updatedAt: now()
        )
        trimToCapacity()
        scheduleSave()
    }

    func clear(track: Track) {
        clear(trackID: track.id, fallbackKey: Self.fallbackKey(for: track))
    }

    func clear(trackID: Int, fallbackKey: String? = nil) {
        var removed = entries.removeValue(forKey: trackID) != nil
        if let fallbackKey, !fallbackKey.isEmpty {
            let matching = entries.values.filter { $0.fallbackKey == fallbackKey }.map(\.trackID)
            for id in matching {
                entries.removeValue(forKey: id)
                removed = true
            }
        }
        if removed {
            scheduleSave()
        }
    }

    func removeAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        scheduleSave()
    }

    /// Synchronously commits any pending changes to disk (for app termination or tests).
    func flush() {
        debounceTask?.cancel()
        debounceTask = nil
        guard isDirty, let fileURL else { return }
        isDirty = false
        let snapshot = Array(entries.values)
        Self.write(snapshot, to: fileURL)
    }

    func waitForPendingWrites() async {
        debounceTask?.cancel()
        debounceTask = nil
        if isDirty {
            commitAsync()
        }
        await writeTask?.value
    }

    private func trimToCapacity() {
        guard entries.count > Self.maximumEntries else { return }
        let sorted = entries.values.sorted { $0.updatedAt > $1.updatedAt }
        let kept = sorted.prefix(Self.maximumEntries)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.trackID, $0) })
    }

    private func scheduleSave() {
        guard fileURL != nil else { return }
        isDirty = true
        guard debounceTask == nil else { return }
        let delay = saveDebounce
        debounceTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard let self else { return }
            self.debounceTask = nil
            self.commitAsync()
        }
    }

    private func commitAsync() {
        guard isDirty, let fileURL else { return }
        isDirty = false
        let snapshot = Array(entries.values)
        let previous = writeTask
        writeTask = Task.detached(priority: .utility) {
            await previous?.value
            Self.write(snapshot, to: fileURL)
        }
    }

    private nonisolated static func write(_ snapshot: [Entry], to fileURL: URL) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            log.error("Failed to save long-audio resume store: \(error.localizedDescription, privacy: .public)")
        }
    }
}
