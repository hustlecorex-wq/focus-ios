import Foundation

/// A search the model has answered, remembered so the same search is instant next time.
struct SearchMemo: Codable {
    var blocked: Bool
    var reason: String
    var at: Date
}

/// A result or video the model has sorted. Keys are the extension's (`v:<id>`, `w:<host><path>`).
struct SiftMemo: Codable {
    var noise: Bool
    var why: String
    var at: Date
    var v: Int
}

struct Recent: Codable, Hashable, Identifiable {
    var query: String
    var youtube: Bool
    var id: String { (youtube ? "y:" : "w:") + query.lowercased() }
}

/// A point on the map, saved on this phone only.
struct Spot: Codable {
    var lat: Double
    var lon: Double
}

/// A new home that counts from `from`.
struct PendingSpot: Codable {
    var spot: Spot
    var from: Date
}

struct StoreData: Codable {
    var searches: [String: SearchMemo] = [:]
    var sift: [String: SiftMemo] = [:]
    var recent: [Recent] = []
    /// Explained or opened anyway: let through for 30 minutes. Keys `s:<search>` or `v:<video id>`.
    var passes: [String: Date] = [:]
    /// Optional, so a file saved by an older version still loads.
    var home: Spot?
    var nextHome: PendingSpot?
}

/// Everything the app remembers, in one JSON file in Application Support. Nothing leaves the phone
/// except the questions to the model.
@MainActor
final class Store {
    static let shared = Store()

    static let searchTTL: TimeInterval = 12 * 3600
    static let siftTTL: TimeInterval = 21 * 24 * 3600
    static let passTTL: TimeInterval = 30 * 60
    static let siftMax = 5000

    private(set) var data = StoreData()
    private let file: URL
    private var pending: Task<Void, Never>?

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("focus-store.json")
        if let raw = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(StoreData.self, from: raw) {
            data = saved
        }
        prune()
    }

    func update(_ change: (inout StoreData) -> Void) {
        change(&data)
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        guard let raw = try? JSONEncoder().encode(data) else { return }
        try? raw.write(to: file, options: .atomic)
    }

    private func prune() {
        let now = Date()
        data.searches = data.searches.filter { now.timeIntervalSince($0.value.at) < Self.searchTTL }
        data.passes = data.passes.filter { now.timeIntervalSince($0.value) < Self.passTTL }
        var sift = data.sift.filter { now.timeIntervalSince($0.value.at) < Self.siftTTL }
        if sift.count > Self.siftMax {
            let keep = sift.sorted { $0.value.at > $1.value.at }.prefix(Self.siftMax)
            sift = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        data.sift = sift
    }
}
