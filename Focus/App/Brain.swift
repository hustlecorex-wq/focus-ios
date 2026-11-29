import Foundation
import JavaScriptCore

/// The Chrome extension's judgement, run as is. Web/brain.js is the extension's focus.js and
/// sift.js bundled (Focus/tools/build-brain.mjs), so the phone asks the model the same questions
/// and reads the answers the same way. Every call is JSON in, JSON out. Main thread only.
@MainActor
final class Brain {
    static let shared = Brain()

    private let context: JSContext
    private let api: JSValue?
    let version: String
    let siftVersion: Int
    /// Videos per question to the model.
    let siftBatch: Int
    /// The answer shape the model is held to (the extension's VERDICT_SCHEMA).
    let schema: Any

    private init() {
        let ctx: JSContext = JSContext()
        ctx.exceptionHandler = { _, error in
            NSLog("Focus brain: %@", error?.toString() ?? "unknown error")
        }
        let source = Bundle.main.url(forResource: "brain", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        ctx.evaluateScript(source)
        let found: JSValue? = ctx.objectForKeyedSubscript("FXBrain")
        let api: JSValue? = (found == nil || found!.isUndefined) ? nil : found
        let schemaText = api?.invokeMethod("schema", withArguments: [])?.toString() ?? "{}"
        context = ctx
        self.api = api
        version = api?.objectForKeyedSubscript("version")?.toString() ?? "missing"
        siftVersion = Int(api?.objectForKeyedSubscript("siftVersion")?.toInt32() ?? 1)
        let batch = Int(api?.objectForKeyedSubscript("siftBatch")?.toInt32() ?? 0)
        siftBatch = batch > 0 ? batch : 10
        schema = (try? JSONSerialization.jsonObject(with: Data(schemaText.utf8))) ?? [String: Any]()
    }

    var ready: Bool { api != nil }

    private func call(_ name: String, _ args: [Any]) -> String? {
        guard let api, let value = api.invokeMethod(name, withArguments: args), !value.isUndefined, !value.isNull else { return nil }
        return value.toString()
    }

    private func json(_ text: String?) -> Any? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private func encode(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    struct Prompt {
        let system: String
        let prompt: String
    }

    struct Decision {
        let blocked: Bool
        let reason: String
    }

    /// An adult search is stopped without asking anyone. Empty when it is not one.
    func searchLocal(_ query: String) -> String {
        call("searchLocal", [query]) ?? ""
    }

    /// The question for a web search or a video, with `because` when they explained a block.
    func prompt(kind: String, query: String = "", title: String = "", channel: String = "", url: String = "",
                because: String? = nil, away: Bool = false) -> Prompt? {
        var page: [String: Any] = ["kind": kind, "query": query, "title": title, "channel": channel, "url": url,
                                   "away": away, "now": Date().timeIntervalSince1970 * 1000]
        if let because { page["because"] = because }
        guard let out = json(call("prompt", [encode(page)])) as? [String: Any],
              let system = out["system"] as? String, let prompt = out["prompt"] as? String else { return nil }
        return Prompt(system: system, prompt: prompt)
    }

    /// The model's answer, weighed like the extension weighs it. Nil when it cannot be read.
    func decide(_ answer: String, explained: Bool, away: Bool = false) -> Decision? {
        guard let out = json(call("decide", [answer, explained, away])) as? [String: Any],
              (out["readable"] as? Bool) == true else { return nil }
        return Decision(blocked: (out["blocked"] as? Bool) == true, reason: (out["reason"] as? String) ?? "")
    }

    struct Prepared {
        let item: [String: Any]?
        let key: String
        let local: (noise: Bool, why: String)?
    }

    /// What a page sent, cleaned, keyed, and settled by the local rules where they can.
    func prepare(_ raw: [[String: Any]], away: Bool = false) -> [Prepared] {
        guard let out = json(call("prepare", [encode(raw), away])) as? [Any] else {
            return raw.map { _ in Prepared(item: nil, key: "", local: nil) }
        }
        return out.map { entry in
            let e = entry as? [String: Any] ?? [:]
            let item = e["item"] as? [String: Any]
            var local: (Bool, String)?
            if let l = e["local"] as? [String: Any] {
                local = ((l["noise"] as? Bool) == true, (l["why"] as? String) ?? "")
            }
            return Prepared(item: item, key: (item?["key"] as? String) ?? "", local: local)
        }
    }

    func siftPrompt(items: [[String: Any]], query: String, site: String, where place: String = "", explain: Bool = false,
                    away: Bool = false) -> Prompt? {
        let p: [String: Any] = ["items": items, "query": query, "site": site, "where": place, "explain": explain, "away": away]
        guard let out = json(call("siftPrompt", [encode(p)])) as? [String: Any],
              let system = out["system"] as? String, let prompt = out["prompt"] as? String else { return nil }
        return Prompt(system: system, prompt: prompt)
    }

    /// The noise items (0 based) in an answer, or nil when it cannot be read.
    func siftParse(_ answer: String, count: Int) -> Set<Int>? {
        guard let list = json(call("siftParse", [answer, count])) as? [Any] else { return nil }
        return Set(list.compactMap { ($0 as? NSNumber)?.intValue })
    }

    func siftWhy(_ answer: String) -> String {
        call("siftWhy", [answer]) ?? ""
    }
}
