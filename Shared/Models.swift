import Foundation

struct ReelCategory: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// SF Symbols name, e.g. "fork.knife".
    var icon: String
    /// Key into CategoryStyle.colors, e.g. "orange".
    var color: String

    init(id: UUID = UUID(), name: String, icon: String, color: String) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
    }

    private enum CodingKeys: String, CodingKey { case id, name, icon, color, emoji }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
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

    static let starter = Library(
        categories: [
            ReelCategory(name: "Recipes", icon: "fork.knife", color: "orange"),
            ReelCategory(name: "Workouts", icon: "dumbbell.fill", color: "green"),
            ReelCategory(name: "Travel", icon: "airplane", color: "blue"),
            ReelCategory(name: "Funny", icon: "face.smiling.inverse", color: "yellow"),
            ReelCategory(name: "Learn", icon: "lightbulb.fill", color: "purple"),
        ],
        reels: []
    )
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

    /// Drops tracking parameters (igsh, utm_…) and the fragment so the same reel shared twice matches.
    /// The post's shortcode and kind ("reel" or "p") from any Instagram link shape:
    /// /reel/CODE, /reels/CODE, /tv/CODE, /p/CODE, or /username/reel/CODE.
    static func shortcode(in url: URL) -> (kind: String, code: String)? {
        guard url.host?.hasSuffix("instagram.com") == true else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        for (index, part) in parts.enumerated() where ["reel", "reels", "tv", "p"].contains(part) && index + 1 < parts.count {
            let code = parts[index + 1]
            guard code.count >= 5, code.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { continue }
            return (part == "p" ? "p" : "reel", code)
        }
        return nil
    }

    /// One clean form per post, e.g. https://www.instagram.com/reel/CODE/ — the only shape
    /// Instagram's embed page accepts (/reels/…, /username/reel/… and /share/… give "link may be broken").
    static func normalized(_ url: URL) -> URL {
        if let found = shortcode(in: url),
           let clean = URL(string: "https://www.instagram.com/\(found.kind)/\(found.code)/") {
            return clean
        }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.query = nil
        parts.fragment = nil
        if parts.host == "instagram.com" { parts.host = "www.instagram.com" }
        if !parts.path.hasSuffix("/") { parts.path += "/" }
        return parts.url ?? url
    }

    /// What makes two links the same post: its shortcode (/p/CODE and /reel/CODE are the same post),
    /// or the cleaned-up link when there's no code (e.g. a /share/ link not yet resolved).
    static func identity(of url: URL) -> String {
        shortcode(in: url)?.code ?? normalized(url).absoluteString
    }

    /// A short label like "Reel · DAbc123" for list rows.
    static func label(for url: URL) -> String {
        let pieces = url.pathComponents.filter { $0 != "/" }
        if let kindIndex = pieces.firstIndex(where: { ["reel", "reels", "p", "tv"].contains($0) }),
           kindIndex + 1 < pieces.count {
            let kind = pieces[kindIndex] == "p" ? "Post" : "Reel"
            return "\(kind) · \(pieces[kindIndex + 1])"
        }
        return url.host ?? url.absoluteString
    }
}
