import Foundation

struct TargetText: Codable, Hashable {
    var lang: String
    var text: String
}

struct HistoryEntry: Codable, Identifiable, Hashable {
    var id: UUID
    var date: Date
    var source: String
    var sourceLang: String
    var targets: [TargetText]
    var model: String
    var pairs: [[String]]?
}

/// Translation history, kept for 30 days in a JSON file under Application Support.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    static let retention: TimeInterval = 30 * 24 * 3600

    @Published private(set) var entries: [HistoryEntry] = []
    private let url = AppPaths.support.appendingPathComponent("history.json")
    private var pruneTimer: Timer?
    /// False while history.json exists but can't be read (it was once written with complete file protection, which
    /// macOS sometimes keeps locked). Until it is read, nothing is written over it; new entries stay in memory.
    private var loaded = false

    private init() {
        loadIfNeeded()
        prune()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in HistoryStore.shared.prune() }
        }
    }

    func upsert(_ entry: HistoryEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            // Re-translating the same text replaces the previous record instead of piling up duplicates.
            entries.removeAll { $0.source == entry.source }
            entries.insert(entry, at: 0)
        }
        save()
    }

    func delete(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    func prune() {
        let cutoff = Date().addingTimeInterval(-Self.retention)
        let before = entries.count
        entries.removeAll { $0.date < cutoff }
        if entries.count != before { save() }
    }

    /// Reads the saved history, merging in anything recorded while it was unreadable.
    func loadIfNeeded() {
        guard !loaded else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { loaded = true; return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url) else { return }
        guard let saved = try? decoder.decode([HistoryEntry].self, from: data) else {
            // Unparseable: keep it aside rather than overwrite it.
            try? FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("damaged.json"))
            loaded = true
            return
        }
        let recent = entries.filter { new in !saved.contains { $0.id == new.id } }
        entries = recent + saved.filter { old in !recent.contains { $0.source == old.source } }
        loaded = true
        if !recent.isEmpty { save() }
    }

    private func save() {
        loadIfNeeded()
        guard loaded else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// What this app's API calls have cost in total, measured from the `usage` of every response. Nothing is shown or
/// limited by it; debug output and benchmarks read it.
@MainActor
final class UsageTracker {
    static let shared = UsageTracker()
    private let defaults = UserDefaults.standard

    private(set) var spend: Double
    private(set) var requests: Int

    private init() {
        spend = defaults.double(forKey: "usage.lifetime")
        requests = defaults.integer(forKey: "usage.requests")
    }

    func record(model: String, usage: TokenUsage) {
        spend += Models.cost(model: model, usage: usage)
        requests += 1
        defaults.set(spend, forKey: "usage.lifetime")
        defaults.set(requests, forKey: "usage.requests")
    }
}
