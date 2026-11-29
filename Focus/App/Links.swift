import Foundation

/// What an address is. The same patterns as the Chrome extension (common/defaults.js and
/// content/generic.js), for the phone's one web view.
enum Links {
    static func host(_ url: URL) -> String {
        (url.host ?? "").lowercased().replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
    }

    private static func on(_ url: URL, _ domain: String) -> Bool {
        let h = host(url)
        return h == domain || h.hasSuffix("." + domain)
    }

    private static func param(_ url: URL, _ name: String) -> String? {
        // Search pages write spaces as "+", which URLComponents leaves as it is.
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems,
              let raw = items.first(where: { $0.name == name })?.value else { return nil }
        return raw.replacingOccurrences(of: "+", with: "%20").removingPercentEncoding ?? raw
    }

    static func isGoogle(_ url: URL) -> Bool {
        host(url).range(of: #"^google\.[a-z.]+$"#, options: .regularExpression) != nil
    }

    /// The query of a Google web search, nil for anything else.
    static func googleQuery(_ url: URL) -> String? {
        guard isGoogle(url), url.path == "/search", let q = param(url, "q")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !q.isEmpty else { return nil }
        return q
    }

    static func isYouTube(_ url: URL) -> Bool { on(url, "youtube.com") || host(url) == "youtu.be" }

    static func youtubeQuery(_ url: URL) -> String? {
        guard on(url, "youtube.com"), url.path == "/results" else { return nil }
        return param(url, "search_query")
    }

    static func videoId(_ url: URL) -> String? {
        if host(url) == "youtu.be" {
            let id = url.path.split(separator: "/").first.map(String.init) ?? ""
            return valid(id) ? id : nil
        }
        guard on(url, "youtube.com") else { return nil }
        if url.path == "/watch", let id = param(url, "v"), valid(id) { return id }
        let parts = url.path.split(separator: "/").map(String.init)
        if parts.count >= 2, parts[0] == "live" || parts[0] == "embed", valid(parts[1]) { return parts[1] }
        return nil
    }

    private static func valid(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_-]{6,20}$"#, options: .regularExpression) != nil
    }

    static func isShorts(_ url: URL) -> Bool {
        on(url, "youtube.com") && url.path.hasPrefix("/shorts")
    }

    /// YouTube's own front page and feeds, except the channels he subscribed to.
    static func isYouTubeFeed(_ url: URL) -> Bool {
        guard on(url, "youtube.com"), !on(url, "music.youtube.com"), !on(url, "studio.youtube.com") else { return false }
        let p = url.path
        return p == "/" || p.isEmpty || p == "/feed/trending" || p == "/feed/explore" || p == "/gaming"
    }

    /// The scroll traps that stay blocked whatever is searched, as in the extension. Nil when allowed.
    static func trap(_ url: URL) -> String? {
        let p = url.path.lowercased()
        let q = url.query?.lowercased() ?? ""
        if on(url, "tiktok.com") { return "TikTok is a feed. It stays blocked." }
        if on(url, "pinterest.com") || host(url).hasPrefix("pinterest.") { return "Pinterest is a feed. It stays blocked." }
        if host(url) == "fb.watch" { return "Facebook videos are a feed. They stay blocked." }
        if on(url, "facebook.com") {
            if p == "/" || p.isEmpty || p == "/home.php" { return "The Facebook feed stays blocked." }
            if p.range(of: #"^/(reel|reels|watch|stories)(/|$)"#, options: .regularExpression) != nil
                || p.range(of: #"^/share/(r|reel|reels)(/|$)"#, options: .regularExpression) != nil
                || p.range(of: #"^(/[^/]+){1,3}/reels(/|$)"#, options: .regularExpression) != nil
                || q.contains("sk=reels") { return "Facebook Reels stay blocked." }
        }
        if on(url, "instagram.com") {
            if p == "/" || p.isEmpty { return "The Instagram feed stays blocked." }
            if p.range(of: #"^/(reels?|explore|stories)(/|$)"#, options: .regularExpression) != nil { return "Instagram Reels, Explore and Stories stay blocked." }
        }
        if on(url, "snapchat.com"), p.range(of: #"^/(spotlight|discover)"#, options: .regularExpression) != nil { return "Snapchat Spotlight stays blocked." }
        if on(url, "twitter.com") || on(url, "x.com") {
            if p.range(of: #"^/(home|explore|i/trending)"#, options: .regularExpression) != nil { return "The X feed stays blocked." }
        }
        if on(url, "reddit.com") {
            if p == "/" || p.isEmpty || p.range(of: #"^/r/(popular|all)(/|$)"#, options: .regularExpression) != nil { return "The Reddit front page stays blocked. Named subreddits open." }
        }
        return nil
    }

    static func googleSearch(_ q: String) -> URL {
        var c = URLComponents(string: "https://www.google.com/search")!
        // udm=14 is Google's "Web" filter: ten plain links, no videos row, no Shorts, no ads block.
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "udm", value: "14")]
        return c.url!
    }

    static func youtubeSearch(_ q: String) -> URL {
        var c = URLComponents(string: "https://m.youtube.com/results")!
        c.queryItems = [URLQueryItem(name: "search_query", value: q)]
        return c.url!
    }

    /// The same Google search with the Web filter on, or nil when a tab (images, news) was picked.
    /// Google's "Short videos" tab (udm=39) is a feed of Shorts and TikToks: it becomes Web too.
    static func withWebFilter(_ url: URL) -> URL? {
        guard isGoogle(url), var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var items = c.queryItems ?? []
        if items.contains(where: { $0.name == "udm" && $0.value == "39" }) {
            items.removeAll { $0.name == "udm" }
        } else if items.contains(where: { $0.name == "udm" || $0.name == "tbm" }) {
            return nil
        }
        c.queryItems = items + [URLQueryItem(name: "udm", value: "14")]
        return c.url
    }

    /// What the bar above the page says: the search, or the site.
    static func label(_ url: URL?) -> String {
        guard let url else { return "" }
        if let q = googleQuery(url) ?? youtubeQuery(url) { return q }
        return host(url)
    }
}
