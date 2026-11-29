import Foundation

enum SearchOutcome {
    /// `checked` is false when the model could not be reached and the search went through anyway.
    case allowed(checked: Bool)
    case blocked(reason: String)
}

struct ExplainOutcome {
    var accepted: Bool
    var reason: String
    /// The model could not be asked: Open anyway is allowed at once, as in the extension.
    var unreachable = false
    /// Under four words: not an answer, so not a refusal either.
    var tooShort = false
}

struct VideoOutcome {
    var noise: Bool
    var why: String
    var title: String
    var channel: String
}

/// Every decision the app makes, cheapest first: local rules, memory, then one model call.
/// When the model cannot be reached it lets things through, like the extension: blocking real
/// work is the failure that gets a filter deleted.
///
/// Home and away have their own rules (see Place), so everything remembered is remembered for the
/// place it was decided in: a search let through at school is asked again at home.
@MainActor
final class Judge {
    static let shared = Judge()

    private var brain: Brain { Brain.shared }
    private var store: Store { Store.shared }
    private var videoTasks: [String: Task<VideoOutcome, Never>] = [:]

    static func norm(_ q: String) -> String {
        q.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func scope(_ away: Bool) -> String { away ? "away:" : "" }

    private func passed(_ key: String) -> Bool {
        guard let at = store.data.passes[key] else { return false }
        return Date().timeIntervalSince(at) < Store.passTTL
    }

    func pass(_ key: String) {
        store.update { $0.passes[key] = Date() }
    }

    /// Known to be fine without asking: answered yes recently, or explained.
    func searchIsClear(_ q: String) -> Bool {
        let scope = Self.scope(Place.shared.away)
        let key = scope + Self.norm(q)
        if passed(scope + "s:" + Self.norm(q)) { return true }
        guard let memo = store.data.searches[key], Date().timeIntervalSince(memo.at) < Store.searchTTL else { return false }
        return !memo.blocked
    }

    // MARK: searches

    func search(_ q: String) async -> SearchOutcome {
        let away = await Place.shared.settledAway()
        let scope = Self.scope(away)
        let key = scope + Self.norm(q)
        if passed(scope + "s:" + Self.norm(q)) { return .allowed(checked: true) }
        let local = brain.searchLocal(q)
        if !local.isEmpty {
            remember(key, blocked: true, reason: local)
            return .blocked(reason: local)
        }
        if let memo = store.data.searches[key], Date().timeIntervalSince(memo.at) < Store.searchTTL {
            return memo.blocked ? .blocked(reason: memo.reason) : .allowed(checked: true)
        }
        guard let p = brain.prompt(kind: "search", query: q, away: away) else { return .allowed(checked: false) }
        do {
            let answer = try await Gemini.ask(system: p.system, prompt: p.prompt, schema: brain.schema)
            guard let d = brain.decide(answer, explained: false, away: away) else { return .allowed(checked: false) }
            let reason = d.reason.isEmpty ? "That search is only entertainment." : d.reason
            remember(key, blocked: d.blocked, reason: reason)
            return d.blocked ? .blocked(reason: reason) : .allowed(checked: true)
        } catch {
            return .allowed(checked: false)
        }
    }

    private func remember(_ key: String, blocked: Bool, reason: String) {
        store.update { $0.searches[key] = SearchMemo(blocked: blocked, reason: reason, at: Date()) }
    }

    /// They say a blocked search or video is for work. The model decides again, on a relaxed floor.
    func explain(_ block: Block, because: String) async -> ExplainOutcome {
        let words = because.split(whereSeparator: { $0.isWhitespace }).count
        if words < 4 { return ExplainOutcome(accepted: false, reason: "Say what you need it for, in a few real words.", tooShort: true) }
        let kind = block.kind == .video ? "video" : "search"
        let away = Place.shared.away
        guard let p = brain.prompt(kind: kind, query: block.query, title: block.title, channel: block.channel,
                                   url: block.url?.absoluteString ?? "", because: because, away: away) else {
            return ExplainOutcome(accepted: false, reason: "The check is not working in this build.", unreachable: true)
        }
        do {
            let answer = try await Gemini.ask(system: p.system, prompt: p.prompt, schema: brain.schema)
            guard let d = brain.decide(answer, explained: true, away: away) else {
                return ExplainOutcome(accepted: false, reason: "The answer made no sense. Try again.", unreachable: true)
            }
            if !d.blocked { passBlock(block) }
            return ExplainOutcome(accepted: !d.blocked, reason: d.reason)
        } catch {
            return ExplainOutcome(accepted: false, reason: "The AI could not be reached.", unreachable: true)
        }
    }

    /// Explained or opened anyway: let this exact search or video through for 30 minutes.
    func passBlock(_ block: Block) {
        let scope = Self.scope(Place.shared.away)
        switch block.kind {
        case .search: pass(scope + "s:" + Self.norm(block.query))
        case .video: if let id = block.videoId { pass(scope + "v:" + id) }
        default: break
        }
    }

    // MARK: lists

    /// One page of results: true for each one that is noise. Same order as `raw`.
    func sift(raw: [[String: Any]], query: String, site: String, where place: String) async -> [Bool] {
        let away = await Place.shared.settledAway()
        let scope = Self.scope(away)
        let prepared = brain.prepare(raw, away: away)
        var noise = Array(repeating: false, count: raw.count)
        var ask: [(index: Int, item: [String: Any], key: String)] = []
        var asked = Set<String>()
        let now = Date()
        for (i, p) in prepared.enumerated() {
            guard let item = p.item, !p.key.isEmpty else { continue }
            if let local = p.local {
                noise[i] = local.noise
                continue
            }
            if passed(scope + p.key) { continue }
            if let memo = store.data.sift[scope + p.key], memo.v == brain.siftVersion, now.timeIntervalSince(memo.at) < Store.siftTTL {
                noise[i] = memo.noise
                continue
            }
            if asked.contains(p.key) { continue }
            asked.insert(p.key)
            ask.append((i, item, p.key))
        }
        guard !ask.isEmpty else { return noise }
        // Short lists are judged better, and asked side by side they take no longer.
        let size = brain.siftBatch
        let parts = stride(from: 0, to: ask.count, by: size).map { Array(ask[$0..<min($0 + size, ask.count)]) }
        let running = parts.map { part in
            Task { () -> [Int] in
                guard let p = brain.siftPrompt(items: part.map { $0.item }, query: query, site: site, where: place, away: away),
                      let answer = try? await Gemini.ask(system: p.system, prompt: p.prompt, schema: brain.schema),
                      let picked = brain.siftParse(answer, count: part.count) else { return [] }
                let at = Date()
                store.update { data in
                    for (j, a) in part.enumerated() {
                        data.sift[scope + a.key] = SiftMemo(noise: picked.contains(j), why: "", at: at, v: self.brain.siftVersion)
                    }
                }
                return part.enumerated().filter { picked.contains($0.offset) }.map { $0.element.index }
            }
        }
        for task in running {
            for i in await task.value { noise[i] = true }
        }
        // The same video twice on one page gets the one answer.
        for (i, p) in prepared.enumerated() where !p.key.isEmpty {
            if let memo = store.data.sift[scope + p.key], memo.noise { noise[i] = true }
        }
        return noise
    }

    // MARK: videos

    /// A video opened on its own. A list already sorted it in most cases, so the answer is instant.
    func video(id: String) async -> VideoOutcome {
        let away = await Place.shared.settledAway()
        let running = Self.scope(away) + id
        if let task = videoTasks[running] { return await task.value }
        let task = Task { await self.judgeVideo(id: id, away: away) }
        videoTasks[running] = task
        let out = await task.value
        videoTasks[running] = nil
        return out
    }

    private func judgeVideo(id: String, away: Bool) async -> VideoOutcome {
        let key = Self.scope(away) + "v:" + id
        let ok = VideoOutcome(noise: false, why: "", title: "", channel: "")
        if passed(key) { return ok }
        if let memo = store.data.sift[key], memo.v == brain.siftVersion, Date().timeIntervalSince(memo.at) < Store.siftTTL {
            if !memo.noise { return ok }
            if !memo.why.isEmpty { return VideoOutcome(noise: true, why: memo.why, title: "", channel: "") }
        }
        let info = await oEmbed(id)
        let raw: [String: Any] = ["url": "https://www.youtube.com/watch?v=\(id)", "title": info.title, "channel": info.channel, "videoId": id]
        guard let prepared = brain.prepare([raw], away: away).first, let item = prepared.item else { return ok }
        if let local = prepared.local {
            return VideoOutcome(noise: local.noise, why: local.noise ? "That is \(local.why)." : "", title: info.title, channel: info.channel)
        }
        // A known noise video without a reason yet still needs its title to explain the block.
        guard !info.title.isEmpty,
              let p = brain.siftPrompt(items: [item], query: "", site: "youtube", explain: true, away: away),
              let answer = try? await Gemini.ask(system: p.system, prompt: p.prompt, schema: brain.schema),
              let picked = brain.siftParse(answer, count: 1) else {
            if let memo = store.data.sift[key], memo.noise {
                return VideoOutcome(noise: true, why: "That video is entertainment.", title: info.title, channel: info.channel)
            }
            return ok
        }
        let noise = picked.contains(0)
        let why = noise ? brain.siftWhy(answer) : ""
        store.update { $0.sift[key] = SiftMemo(noise: noise, why: why, at: Date(), v: self.brain.siftVersion) }
        return VideoOutcome(noise: noise, why: why.isEmpty && noise ? "That video is entertainment." : why, title: info.title, channel: info.channel)
    }

    /// Title and channel of a video from YouTube's oEmbed, the same source the extension uses.
    private func oEmbed(_ id: String) async -> (title: String, channel: String) {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(id)"), URLQueryItem(name: "format", value: "json")]
        guard let url = c.url else { return ("", "") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("", "") }
        return ((obj["title"] as? String) ?? "", (obj["author_name"] as? String) ?? "")
    }
}
