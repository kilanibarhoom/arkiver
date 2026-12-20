import Foundation

/// Pulls a post's video or image URL out of Instagram page HTML.
/// Kept free of UIKit/WebKit so it can be tested on its own.
enum ReelPageParser {
    /// The full-size image of a photo post's embed page.
    static func photoURL(inHTML html: String) -> URL? {
        let patterns = [
            #"class="EmbeddedMediaImage"[^>]*?src="(https://[^"]+)""#,
            #"<img[^>]+class="EmbeddedMediaImage"[^>]+src="(https://[^"]+)""#,
            #"<meta[^>]+property="og:image"[^>]+content="(https://[^"]+)""#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { continue }
            if let url = URL(string: unescape(String(html[range]))) { return url }
        }
        return nil
    }

    /// Finds this reel's video URL in a page's embedded JSON or meta tags.
    ///
    /// Instagram's full reel page also carries other posts (suggested reels), so a video URL is accepted
    /// only when the post code closest to it in the page is this reel's own code. Pages without any
    /// post codes (plain meta tags) are only trusted when they hold a single video.
    static func videoURL(inHTML html: String, shortcode: String?) -> URL? {
        let q = #"\\*""#
        let patterns = [
            q + "video_url" + q + #"\s*:\s*"# + q + #"(https?:[^"]+)"#,
            q + "video_versions" + q + #"\s*:\s*\[\s*\{[^\]]*?"# + q + "url" + q + #"\s*:\s*"# + q + #"(https?:[^"]+)"#,
            #"<meta[^>]+property="og:video(?::secure_url)?"[^>]+content="(https?:[^"]+)""#,
        ]
        let ns = html as NSString
        let all = NSRange(location: 0, length: ns.length)
        var candidates: [(url: URL, at: Int)] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: html, range: all) {
                if let url = URL(string: unescape(ns.substring(with: match.range(at: 1)))), url.scheme == "https" {
                    candidates.append((url, match.range.location))
                }
            }
        }
        guard !candidates.isEmpty else { return nil }

        let codePattern = q + "(?:shortcode|code)" + q + #"\s*:\s*"# + q + #"([A-Za-z0-9_-]{5,})"#
        let codes: [(code: String, at: Int)] = (try? NSRegularExpression(pattern: codePattern))
            .map { $0.matches(in: html, range: all).map { (ns.substring(with: $0.range(at: 1)), $0.range.location) } } ?? []

        guard let shortcode, !codes.isEmpty else {
            // No post codes to check against: only trust a page with exactly one distinct video.
            let distinct = Set(candidates.map(\.url))
            return distinct.count == 1 ? distinct.first : nil
        }
        for candidate in candidates.sorted(by: { $0.at < $1.at }) {
            let nearest = codes.min { abs($0.at - candidate.at) < abs($1.at - candidate.at) }
            if nearest?.code == shortcode { return candidate.url }
        }
        return nil
    }

    /// True when the page is this post's page (or there's no code to check).
    static func pageIsAbout(_ shortcode: String?, html: String) -> Bool {
        guard let shortcode else { return true }
        return html.contains(shortcode)
    }

    /// `https:\\\/\\\/host\\\/a.mp4?x=1\\u0026y=2` → `https://host/a.mp4?x=1&y=2`
    static func unescape(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: #"\\+u0026"#, with: "&", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\+u002[fF]"#, with: "/", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\", with: "")
        return ReelMetadataFetcher.decodeEntities(text)
    }
}
