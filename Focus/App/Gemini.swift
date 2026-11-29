import Foundation

/// The model, asked straight from the phone with the free Gemini key that CI bakes into
/// Info.plist (FXGeminiKey, from the GEMINI_API_KEY Actions secret; never in git).
///
/// Same request as the extension's eval: temperature 0, JSON held to the verdict schema, no
/// thinking budget (the free models answer 400 to one). A no-billing AI Studio key gives each model
/// its own daily quota, so an exhausted one hands over to the next.
enum Gemini {
    static let models = ["gemini-flash-lite-latest", "gemini-3.1-flash-lite", "gemini-2.5-flash-lite"]

    enum Failure: Error {
        case noKey
        case refusedKey(Int)
        case unavailable(String)
    }

    static var key: String {
        (Bundle.main.object(forInfoDictionaryKey: "FXGeminiKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static var hasKey: Bool { key.count > 20 }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 9
        config.timeoutIntervalForResource = 12
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func ask(system: String, prompt: String, schema: Any) async throws -> String {
        guard hasKey else { throw Failure.noKey }
        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": [
                "temperature": 0,
                "maxOutputTokens": 600,
                "responseMimeType": "application/json",
                "responseSchema": schema,
            ],
        ]
        let payload = try JSONSerialization.data(withJSONObject: body)
        var last = "no answer"
        for model in models {
            var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
            request.httpMethod = "POST"
            request.httpBody = payload
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            // In this header: as a Bearer token Google answers with a misleading OAuth error.
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 {
                    let text = textOf(data)
                    if !text.isEmpty { return text }
                    last = "\(model) gave an empty answer"
                    continue
                }
                if status == 401 || status == 403 { throw Failure.refusedKey(status) }
                last = "\(model) answered \(status)"
            } catch let failure as Failure {
                throw failure
            } catch {
                last = "\(model): \(error.localizedDescription)"
            }
        }
        throw Failure.unavailable(last)
    }

    private static func textOf(_ data: Data) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return "" }
        return parts.compactMap { $0["text"] as? String }.joined()
    }
}
