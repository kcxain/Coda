import Foundation
import os.log

/// For each song, the best tier the sources had for a playback goal, as the
/// last full resolution found it. A local copy at least that good plays
/// without asking the sources again until the answer goes stale
/// (`AudioCache.bestLifetime`): a download of a song no source has at the
/// expected tier does not start a race every time it plays.
actor BestOfferMemory {
    static let shared = BestOfferMemory()

    struct Offer: Codable, Equatable {
        var goal: QualityRace.Goal
        /// The tier the winning stream served; nil when it was not known.
        var best: String?
        var checkedAt: Date
    }

    /// Songs remembered at most; the oldest go first.
    static let capacity = 3000

    private var offers: [Int: Offer] = [:]
    private let fileURL: URL?
    private let saveDebounce: Duration
    private var isDirty = false
    private var debounceTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private static let log = Logger(subsystem: "wow.caicai.coda", category: "audio-source")

    /// - Parameter fileURL: nil keeps the answers in memory only (tests).
    init(fileURL: URL? = CodaDirectories.applicationSupport("Playback").appendingPathComponent("best-offers.json"),
         saveDebounce: Duration = .seconds(6),
         now: Date = Date()) {
        self.fileURL = fileURL
        self.saveDebounce = saveDebounce
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([Int: Offer].self, from: data) {
            offers = stored.filter { now.timeIntervalSince($0.value.checkedAt) < AudioCache.bestLifetime }
        }
    }

    /// A full resolution for `goal` chose a stream serving `best`.
    func record(trackID: Int, goal: QualityRace.Goal, best: String?, now: Date = Date()) {
        offers[trackID] = Offer(goal: goal, best: best, checkedAt: now)
        if offers.count > Self.capacity {
            let oldest = offers.sorted { $0.value.checkedAt < $1.value.checkedAt }.prefix(offers.count - Self.capacity)
            for (id, _) in oldest { offers[id] = nil }
        }
        scheduleSave()
    }

    /// The lowest rank (`AudioCache.rank`) a local copy needs to be as good
    /// as anything the sources had for `goal`; nil when nothing recent is known.
    func floor(trackID: Int, goal: QualityRace.Goal, now: Date = Date()) -> Int? {
        guard let offer = offers[trackID], now.timeIntervalSince(offer.checkedAt) < AudioCache.bestLifetime,
              offer.goal.covers(goal) else { return nil }
        return AudioCache.rank(offer.best)
    }

    func removeAll() {
        offers.removeAll()
        isDirty = true
        commitSaveNow()
    }

    /// Flushes any debounced disk write and waits for it to finish.
    func flush() async {
        debounceTask?.cancel()
        debounceTask = nil
        if isDirty {
            commitSaveNow()
        }
        await writeTask?.value
    }

    private func scheduleSave() {
        guard fileURL != nil else { return }
        isDirty = true
        guard debounceTask == nil else { return }
        let delay = saveDebounce
        debounceTask = Task {
            do { try await Task.sleep(for: delay) }
            catch { return }
            self.debounceTask = nil
            self.commitSaveNow()
        }
    }

    private func commitSaveNow() {
        debounceTask?.cancel()
        debounceTask = nil
        guard isDirty, let fileURL else { return }
        isDirty = false
        let snapshot = offers
        let previous = writeTask
        writeTask = Task.detached(priority: .utility) {
            await previous?.value
            do {
                try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
            } catch {
                Self.log.error("save best offers error=\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
