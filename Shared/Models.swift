import Foundation

struct ReelCategory: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// SF Symbols name, e.g. "fork.knife".
    var icon: String
    /// Key into CategoryStyle.colors, e.g. "orange".
    var color: String
    /// The app whose tab this category belongs to. Categories aren't shared between apps.
    var platform: Platform

    init(id: UUID = UUID(), name: String, icon: String, color: String, platform: Platform) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.platform = platform
    }

    private enum CodingKeys: String, CodingKey { case id, name, icon, color, emoji, platform }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        // Categories saved before they were per app were shared; they start out as Instagram's,
        // and ReelStore gives the other apps their own copies of the ones their videos used.
        platform = (try? c.decodeIfPresent(Platform.self, forKey: .platform)) ?? .instagram
        if let icon = try c.decodeIfPresent(String.self, forKey: .icon) {
            self.icon = icon
            color = try c.decodeIfPresent(String.self, forKey: .color) ?? "blue"
        } else {
            // Older versions stored an emoji; swap it for a matching icon.
            let emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? ""
            (icon, color) = CategoryStyle.fromLegacyEmoji(emoji)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(icon, forKey: .icon)
        try c.encode(color, forKey: .color)
        try c.encode(platform, forKey: .platform)
    }
}

struct SavedReel: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var url: URL
    var note: String = ""
    /// nil means "Unsorted".
    var categoryID: UUID?
    var dateAdded: Date = Date()
    /// Author and caption from the reel's page, e.g. "Just An Egg: Let's set a world record…".
    var title: String?
    /// True once a thumbnail has been saved for this reel.
    var hasThumbnail: Bool?
    /// The channel or account that posted it, when known separately from the title (YouTube).
    var author: String?

    /// Which app the link is from. Older saves are all Instagram.
    var platform: Platform { Platform(url: url) ?? .instagram }

    /// What to show as the reel's name: your note, else the caption, else the reel ID.
    var displayTitle: String {
        if !note.isEmpty { return note }
        if let title, !title.isEmpty { return title }
        return ReelLink.label(for: url)
    }
}

struct Library: Codable {
    var categories: [ReelCategory]
    var reels: [SavedReel]

    /// A fresh install: the same starter categories in every app's tab.
    static var starter: Library {
        Library(categories: Platform.allCases.flatMap { platform in
            [
                ReelCategory(name: "Recipes", icon: "fork.knife", color: "orange", platform: platform),
                ReelCategory(name: "Workouts", icon: "dumbbell.fill", color: "green", platform: platform),
                ReelCategory(name: "Travel", icon: "airplane", color: "blue", platform: platform),
                ReelCategory(name: "Funny", icon: "face.smiling.inverse", color: "yellow", platform: platform),
                ReelCategory(name: "Learn", icon: "lightbulb.fill", color: "purple", platform: platform),
            ]
        }, reels: [])
    }
}

/// The apps reels can be saved from. Each gets its own tab.
enum Platform: String, CaseIterable, Identifiable, Codable {
    case instagram, tiktok, youtube, facebook, x

    var id: String { rawValue }

    var name: String {
        switch self {
        case .instagram: "Instagram"
        case .tiktok: "TikTok"
        case .youtube: "YouTube"
        case .facebook: "Facebook"
        case .x: "X"
        }
    }

    /// Image name in Logos.xcassets (template images, tinted by the view).
    var logo: String { "logo-\(rawValue)" }

    /// Which app a link belongs to, from its host; nil for any other site.
    init?(url: URL) {
        guard let host = url.host?.lowercased() else { return nil }
        func matches(_ domains: [String]) -> Bool {
            domains.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        if matches(["instagram.com"]) { self = .instagram }
        else if matches(["tiktok.com"]) { self = .tiktok }
        else if matches(["youtube.com", "youtu.be", "youtube-nocookie.com"]) { self = .youtube }
        else if matches(["facebook.com", "fb.watch", "fb.com"]) { self = .facebook }
        else if matches(["x.com", "twitter.com"]) { self = .x }
        else { return nil }
    }
}

enum ReelLink {
    /// Finds the first http(s) link in shared text, e.g. "Check this out https://www.instagram.com/reel/abc/?igsh=xyz".
    static func firstURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range)
            .compactMap(\.url)
            .first { $0.scheme == "http" || $0.scheme == "https" }
    }

    /// The post's shortcode and kind ("reel" or "p") from any Instagram link shape:
    /// /reel/CODE, /reels/CODE, /tv/CODE, /p/CODE, or /username/reel/CODE.
    static func shortcode(in url: URL) -> (kind: String, code: String)? {
        guard Platform(url: url) == .instagram else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        for (index, part) in parts.enumerated() where ["reel", "reels", "tv", "p"].contains(part) && index + 1 < parts.count {
            let code = parts[index + 1]
            guard code.count >= 5, code.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { continue }
            return (part == "p" ? "p" : "reel", code)
        }
        return nil
    }

    /// The video or post ID in a TikTok, YouTube, Facebook or X link, with the clean link built from it.
    /// nil for short links (vm.tiktok.com/…, fb.watch/…, facebook.com/share/…) until they're resolved.
    static func post(in url: URL) -> (id: String, clean: URL)? {
        guard let platform = Platform(url: url), platform != .instagram else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        if platform == .youtube { return youtubeVideo(in: url, parts: parts) }
        // X's earliest posts have short IDs (/jack/status/20); TikTok and Facebook IDs are long.
        let minDigits = platform == .x ? 1 : 5
        func number(after keys: [String]) -> (index: Int, id: String)? {
            for (index, part) in parts.enumerated() where keys.contains(part) && index + 1 < parts.count {
                let id = parts[index + 1].replacingOccurrences(of: ".html", with: "")
                if id.count >= minDigits, id.allSatisfy(\.isNumber) { return (index, id) }
            }
            return nil
        }
        switch platform {
        case .tiktok:
            // /@user/video/ID, /@user/photo/ID, or the mobile /v/ID.html
            if let found = number(after: ["video", "photo"]) {
                let user = found.index > 0 && parts[found.index - 1].hasPrefix("@") ? parts[found.index - 1] : "@"
                return (found.id, URL(string: "https://www.tiktok.com/\(user)/\(parts[found.index])/\(found.id)")!)
            }
            if let found = number(after: ["v"]) {
                return (found.id, URL(string: "https://www.tiktok.com/@/video/\(found.id)")!)
            }
        case .x:
            // /user/status/ID (maybe followed by /photo/1 or /video/1), or /i/status/ID
            if let found = number(after: ["status", "statuses"]) {
                let user = found.index > 0 ? parts[found.index - 1] : "i"
                return (found.id, URL(string: "https://x.com/\(user)/status/\(found.id)")!)
            }
        case .facebook:
            if let found = number(after: ["reel"]) {
                return (found.id, URL(string: "https://www.facebook.com/reel/\(found.id)/")!)
            }
            if let found = number(after: ["videos"]) {
                let owner = found.index > 0 ? parts[found.index - 1] + "/" : ""
                return (found.id, URL(string: "https://www.facebook.com/\(owner)videos/\(found.id)/")!)
            }
            // /watch/?v=ID
            if parts.first == "watch",
               let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value,
               id.count >= 5, id.allSatisfy(\.isNumber) {
                return (id, URL(string: "https://www.facebook.com/watch/?v=\(id)")!)
            }
        case .instagram, .youtube:
            break
        }
        return nil
    }

    /// A YouTube video's 11-character ID from youtu.be/ID, /watch?v=ID, /shorts/ID, /live/ID or /embed/ID.
    /// Shorts keep their /shorts/ link so they open in YouTube's Shorts player; the rest become /watch?v=ID.
    private static func youtubeVideo(in url: URL, parts: [String]) -> (id: String, clean: URL)? {
        func isVideoID(_ text: String) -> Bool {
            text.count == 11 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        }
        let host = url.host?.lowercased() ?? ""
        var id: String?
        var isShort = false
        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            id = parts.first
        } else if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value {
            id = v
        } else if let index = parts.firstIndex(where: { ["shorts", "live", "embed", "v"].contains($0) }), index + 1 < parts.count {
            id = parts[index + 1]
            isShort = parts[index] == "shorts"
        }
        guard let id, isVideoID(id) else { return nil }
        let clean = isShort ? "https://www.youtube.com/shorts/\(id)" : "https://www.youtube.com/watch?v=\(id)"
        return (id, URL(string: clean)!)
    }

    /// True when the link names one specific post (rather than a short link that still has to be followed).
    static func hasPostID(_ url: URL) -> Bool {
        shortcode(in: url) != nil || post(in: url) != nil
    }

    /// One clean form per post, e.g. https://www.instagram.com/reel/CODE/ — the only shape
    /// Instagram's embed page accepts (/reels/…, /username/reel/… and /share/… give "link may be broken").
    static func normalized(_ url: URL) -> URL {
        if let found = shortcode(in: url),
           let clean = URL(string: "https://www.instagram.com/\(found.kind)/\(found.code)/") {
            return clean
        }
        if let found = post(in: url) { return found.clean }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.query = nil
        parts.fragment = nil
        if parts.host == "instagram.com" { parts.host = "www.instagram.com" }
        if !parts.path.hasSuffix("/") { parts.path += "/" }
        return parts.url ?? url
    }

    /// What makes two links the same post: its shortcode (/p/CODE and /reel/CODE are the same post),
    /// the app plus numeric ID elsewhere, or the cleaned-up link when there's no ID yet (an unresolved short link).
    static func identity(of url: URL) -> String {
        if let code = shortcode(in: url)?.code { return code }
        if let found = post(in: url), let platform = Platform(url: url) { return "\(platform.rawValue):\(found.id)" }
        return normalized(url).absoluteString
    }

    /// The app's own embeddable player for a TikTok, Facebook or X post.
    static func embedURL(for url: URL) -> URL? {
        guard let platform = Platform(url: url), let found = post(in: url) else { return nil }
        switch platform {
        case .tiktok:
            return URL(string: "https://www.tiktok.com/player/v1/\(found.id)?autoplay=1&loop=1&rel=0&description=1&music_info=1")
        case .x:
            return URL(string: "https://platform.twitter.com/embed/Tweet.html?id=\(found.id)&theme=dark&dnt=true")
        case .facebook:
            var parts = URLComponents(string: "https://www.facebook.com/plugins/video.php")!
            parts.queryItems = [
                URLQueryItem(name: "href", value: found.clean.absoluteString),
                URLQueryItem(name: "show_text", value: "false"),
                URLQueryItem(name: "autoplay", value: "true"),
            ]
            return parts.url
        case .instagram, .youtube:
            return nil  // Instagram plays natively; YouTube opens in the YouTube app
        }
    }

    /// A short label like "Reel · DAbc123" or "TikTok · 7351…" for list rows.
    static func label(for url: URL) -> String {
        if let platform = Platform(url: url), platform != .instagram {
            if let found = post(in: url) { return "\(platform.name) · \(found.id)" }
            return platform.name
        }
        let pieces = url.pathComponents.filter { $0 != "/" }
        if let kindIndex = pieces.firstIndex(where: { ["reel", "reels", "p", "tv"].contains($0) }),
           kindIndex + 1 < pieces.count {
            let kind = pieces[kindIndex] == "p" ? "Post" : "Reel"
            return "\(kind) · \(pieces[kindIndex + 1])"
        }
        return url.host ?? url.absoluteString
    }
}
