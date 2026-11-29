import Foundation
import SwiftUI

enum Engine: String {
    case web
    case youtube
}

/// Something that was stopped, and what the screen over it says.
struct Block: Identifiable {
    enum Kind {
        case search
        case video
        case shorts
        case trap
    }

    let id = UUID()
    var kind: Kind
    var query = ""
    var title = ""
    var channel = ""
    var url: URL?
    var videoId: String?
    var reason: String

    /// Searches and videos can be explained. Shorts and the feeds stay shut, as in the extension.
    var canExplain: Bool { kind == .search || kind == .video }

    var headline: String {
        switch kind {
        case .search: return "Not this search."
        case .video: return "Not this video."
        case .shorts, .trap: return "Not in here."
        }
    }

    var subject: String {
        switch kind {
        case .search: return query.isEmpty ? "" : "\u{201C}\(query)\u{201D}"
        case .video: return [title, channel].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        case .shorts, .trap: return url.map { Links.host($0) } ?? ""
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var browsing = false
    @Published var block: Block?
    @Published var checking = false
    @Published var engine: Engine = .web
    @Published var text = ""
    @Published var note: String?
    @Published private(set) var recent: [Recent] = []
    /// Bumped to put the cursor back in the search field.
    @Published var focusField = 0

    private init() {
        recent = Store.shared.data.recent
    }

    /// Why nothing will be checked, when that is the case. Shown under the search field.
    var setupProblem: String? {
        if !Brain.shared.ready { return "The rules did not load. Searches are not checked." }
        if !Gemini.hasKey { return "This build has no AI key. Searches are not checked." }
        return nil
    }

    func submit() {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !checking else { return }
        Task { await run(q, engine: engine) }
    }

    func run(_ q: String, engine: Engine) async {
        note = nil
        if engine == .youtube {
            // A YouTube search is never stopped as a whole: its junk videos are hidden instead.
            remember(q, youtube: true)
            open(Links.youtubeSearch(q))
            return
        }
        checking = true
        let outcome = await Judge.shared.search(q)
        checking = false
        switch outcome {
        case .allowed(let checked):
            if !checked, setupProblem == nil { note = "Could not check that one, so it opened." }
            remember(q, youtube: false)
            open(Links.googleSearch(q))
        case .blocked(let reason):
            block = Block(kind: .search, query: q, url: Links.googleSearch(q), reason: reason)
        }
    }

    /// A search started inside a page: Google's own box, a related search link.
    func checkInPage(_ q: String, url: URL) async {
        guard !checking else { return }
        checking = true
        let outcome = await Judge.shared.search(q)
        checking = false
        let target = Links.withWebFilter(url) ?? url
        switch outcome {
        case .allowed:
            remember(q, youtube: false)
            Browser.shared.load(target)
        case .blocked(let reason):
            block = Block(kind: .search, query: q, url: target, reason: reason)
        }
    }

    func open(_ url: URL) {
        browsing = true
        Browser.shared.load(url)
    }

    func goHome(youtube: Bool = false) {
        if youtube { engine = .youtube }
        browsing = false
        Browser.shared.park()
        focusField += 1
    }

    /// The bar above the page: back to the search field with the search in it.
    func editSearch() {
        if let q = Browser.shared.currentQuery {
            text = q
            engine = Browser.shared.onYouTube ? .youtube : .web
        }
        goHome()
    }

    func dismissBlock() {
        block = nil
        if !browsing { focusField += 1 }
    }

    /// An accepted explanation, or Open anyway after the wait.
    func openAnyway(_ b: Block) {
        Judge.shared.passBlock(b)
        if let id = b.videoId { Browser.shared.forgetGate(id) }
        block = nil
        if let url = b.url { open(url) }
    }

    func use(_ r: Recent) {
        text = r.query
        engine = r.youtube ? .youtube : .web
        submit()
    }

    func forget(_ r: Recent) {
        Store.shared.update { $0.recent.removeAll { $0.id == r.id } }
        recent = Store.shared.data.recent
    }

    private func remember(_ q: String, youtube: Bool) {
        let entry = Recent(query: q, youtube: youtube)
        Store.shared.update { data in
            data.recent.removeAll { $0.id == entry.id }
            data.recent.insert(entry, at: 0)
            if data.recent.count > 6 { data.recent.removeLast(data.recent.count - 6) }
        }
        recent = Store.shared.data.recent
    }

    /// Launch arguments for the simulator screenshots on CI: `-fxDemo blocked|search|youtube <words>`.
    func demo(_ args: [String]) {
        guard let i = args.firstIndex(of: "-fxDemo"), i + 1 < args.count else { return }
        let rest = args.dropFirst(i + 2).joined(separator: " ")
        switch args[i + 1] {
        case "blocked":
            block = Block(kind: .search, query: rest.isEmpty ? "messi goals tonight" : rest, reason: "Football highlights will not move you forward.")
        case "search":
            text = rest
            engine = .web
            submit()
        case "youtube":
            text = rest
            engine = .youtube
            submit()
        default:
            break
        }
    }
}
