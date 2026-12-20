import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Caption and preview image for a saved link.
struct ReelMetadata {
    var title: String?
    /// The channel, when the source gives it apart from the title (YouTube).
    var author: String?
    var thumbnailJPEG: Data?
    /// The reel's real address, when the saved link was a redirect (e.g. instagram.com/share/…).
    var canonicalURL: URL?
}

enum ReelMetadataFetcher {
    static let safariUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Caption and thumbnail for a saved link, from the best public source for its app:
    /// Instagram's page tags, TikTok's and X's oEmbed, Facebook's page tags (often withheld when signed out).
    /// Short links (vm.tiktok.com/…, fb.watch/…, /share/…) are followed first and reported as canonicalURL.
    /// - Parameter cookies: Instagram cookies from the in-app sign-in, so reels that need a login also work.
    static func fetch(_ url: URL, cookies: [HTTPCookie] = []) async -> ReelMetadata? {
        let platform = Platform(url: url) ?? .instagram
        if platform == .instagram { return await openGraph(url, cookies: cookies) }

        var page = ReelLink.normalized(url)
        var resolved: URL?
        if !ReelLink.hasPostID(page), let found = await resolve(page) {
            page = found
            resolved = found
        }
        var result: ReelMetadata?
        switch platform {
        case .tiktok:
            // In some regions TikTok's oEmbed leaves out the caption and cover; the video page has both.
            result = await oEmbed(endpoint: "https://www.tiktok.com/oembed", for: page)
            if result?.thumbnailJPEG == nil || result?.title == nil, let fromPage = await tiktokPage(page) {
                var merged = result ?? ReelMetadata()
                merged.title = merged.title ?? fromPage.title
                merged.thumbnailJPEG = merged.thumbnailJPEG ?? fromPage.thumbnailJPEG
                result = merged
            }
        case .x:
            result = await oEmbed(endpoint: "https://publish.twitter.com/oembed", for: page)
        case .youtube:
            result = await youtube(page)
        case .facebook:
            result = await openGraph(page, cookies: [])
        case .instagram:
            break
        }
        if let resolved {
            var withLink = result ?? ReelMetadata()
            withLink.canonicalURL = resolved
            return withLink
        }
        return result
    }

    /// Follows a short link to the post it points to. Most redirect; Facebook's /share/r/… links
    /// instead return a page whose og:url names the reel, and Facebook may send signed-out
    /// visitors to its login page with the post in a `next=` parameter.
    static func resolve(_ url: URL) async -> URL? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(safariUA, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await URLSession.shared.data(for: request), let final = response.url else { return nil }
        if ReelLink.hasPostID(final) { return ReelLink.normalized(final) }
        if let next = URLComponents(url: final, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "next" })?.value,
           let nextURL = URL(string: next), ReelLink.hasPostID(nextURL) {
            return ReelLink.normalized(nextURL)
        }
        if let html = String(data: data, encoding: .utf8),
           let og = metaContent("og:url", in: html), let ogURL = URL(string: og), ReelLink.hasPostID(ogURL) {
            return ReelLink.normalized(ogURL)
        }
        return nil
    }

    /// The page's og:title and og:image tags.
    private static func openGraph(_ url: URL, cookies: [HTTPCookie]) async -> ReelMetadata? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(safariUA, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if !cookies.isEmpty {
            for (key, value) in HTTPCookie.requestHeaderFields(with: cookies) {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8) else { return nil }

        var result = ReelMetadata()
        if let finalURL = response.url, ReelLink.hasPostID(finalURL),
           ReelLink.normalized(finalURL) != ReelLink.normalized(url) {
            result.canonicalURL = ReelLink.normalized(finalURL)
        }
        if result.canonicalURL == nil, !ReelLink.hasPostID(url),
           let og = metaContent("og:url", in: html), let ogURL = URL(string: og), ReelLink.hasPostID(ogURL) {
            result.canonicalURL = ReelLink.normalized(ogURL)
        }
        result.title = metaContent("og:title", in: html).map(cleanTitle)
        if let imageString = metaContent("og:image", in: html), let imageURL = URL(string: imageString) {
            result.thumbnailJPEG = await thumbnail(from: imageURL)
        }
        return (result.title == nil && result.thumbnailJPEG == nil) ? nil : result
    }

    /// A public oEmbed endpoint (TikTok, X): author, caption and (TikTok only) a thumbnail.
    private static func oEmbed(endpoint: String, for page: URL) async -> ReelMetadata? {
        guard var parts = URLComponents(string: endpoint) else { return nil }
        parts.queryItems = [URLQueryItem(name: "url", value: page.absoluteString), URLQueryItem(name: "omit_script", value: "1")]
        guard let api = parts.url,
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: api, timeoutInterval: 12)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        var result = ReelMetadata()
        let author = (json["author_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var caption = json["title"] as? String
        if caption == nil || caption?.isEmpty == true, let html = json["html"] as? String {
            caption = postText(inEmbedHTML: html)
        }
        let text = caption.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        switch (author, text) {
        case let (author?, text?): result.title = "\(author): \(text)"
        case let (author?, nil): result.title = author
        case let (nil, text?): result.title = text
        default: break
        }
        if let thumb = json["thumbnail_url"] as? String, let thumbURL = URL(string: thumb) {
            result.thumbnailJPEG = await thumbnail(from: thumbURL)
        }
        return (result.title == nil && result.thumbnailJPEG == nil) ? nil : result
    }

    /// Caption, author and cover from a TikTok video page's own data.
    private static func tiktokPage(_ page: URL) async -> ReelMetadata? {
        guard let item = await TikTokPage.item(for: page) else { return nil }
        var result = ReelMetadata()
        let author = item["author"] as? [String: Any]
        let name = [author?["nickname"] as? String, author?["uniqueId"] as? String]
            .compactMap { $0 }.first { !$0.isEmpty }
        let desc = (item["desc"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        switch (name, desc) {
        case let (name?, desc?): result.title = "\(name): \(desc)"
        case let (name?, nil): result.title = name
        case let (nil, desc?): result.title = desc
        default: break
        }
        let video = item["video"] as? [String: Any]
        if let cover = (video?["cover"] as? String) ?? (video?["originCover"] as? String), let coverURL = URL(string: cover) {
            result.thumbnailJPEG = await thumbnail(from: coverURL)
        }
        return (result.title == nil && result.thumbnailJPEG == nil) ? nil : result
    }

    /// A YouTube video's title, channel and thumbnail from YouTube's public oEmbed address.
    private static func youtube(_ page: URL) async -> ReelMetadata? {
        guard var parts = URLComponents(string: "https://www.youtube.com/oembed") else { return nil }
        parts.queryItems = [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "url", value: page.absoluteString)]
        guard let api = parts.url,
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: api, timeoutInterval: 12)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var result = ReelMetadata()
        result.title = (json["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        result.author = (json["author_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // oEmbed's thumbnail is 4:3 with black bars; YouTube also serves 16:9 ones (hq720 isn't there for
        // every video, and a missing size comes back as a 404 with a placeholder image).
        var candidates: [URL] = []
        if let id = ReelLink.post(in: page)?.id {
            candidates += ["hq720", "mqdefault"].compactMap { URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg") }
        }
        if let thumb = json["thumbnail_url"] as? String, let thumbURL = URL(string: thumb) { candidates.append(thumbURL) }
        for candidate in candidates {
            guard let (data, response) = try? await URLSession.shared.data(from: candidate),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let jpeg = downscaledJPEG(data, maxPixels: 640) else { continue }
            result.thumbnailJPEG = jpeg
            break
        }
        return (result.title == nil && result.thumbnailJPEG == nil) ? nil : result
    }

    /// The post's text from X's embed HTML: the first <p>…</p>, without tags or the trailing pic.twitter.com link.
    private static func postText(inEmbedHTML html: String) -> String? {
        guard let start = html.range(of: "<p"), let open = html[start.upperBound...].range(of: ">"),
              let end = html[open.upperBound...].range(of: "</p>") else { return nil }
        var text = String(html[open.upperBound..<end.lowerBound])
        text = text.replacingOccurrences(of: "<br>", with: " ")
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: #"\s*pic\.twitter\.com/\S+"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func thumbnail(from url: URL) async -> Data? {
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return downscaledJPEG(data, maxPixels: 540)
    }

    // MARK: Parsing

    private static func metaContent(_ property: String, in html: String) -> String? {
        let pattern = "<meta[^>]+property=\"\(NSRegularExpression.escapedPattern(for: property))\"[^>]+content=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { return nil }
        let value = decodeEntities(String(html[range]))
        return value.isEmpty ? nil : value
    }

    /// `Just An Egg on Instagram: "Let's set a world record…"` → `Just An Egg: Let's set a world record…`
    private static func cleanTitle(_ title: String) -> String {
        var text = title.replacingOccurrences(of: "\u{200E}", with: "").replacingOccurrences(of: "\u{200F}", with: "")
        text = text.replacingOccurrences(of: " on Instagram: ", with: ": ")
        text = text.replacingOccurrences(of: "\"", with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ string: String) -> String {
        var text = string
        let named = ["&amp;": "&", "&quot;": "\"", "&#039;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return text }
        let ns = text as NSString
        var output = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            output += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let isHex = ns.substring(with: match.range(at: 1)) == "x"
            let digits = ns.substring(with: match.range(at: 2))
            if let code = UInt32(digits, radix: isHex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                output.unicodeScalars.append(scalar)
            } else {
                output += ns.substring(with: match.range)
            }
            last = match.range.location + match.range.length
        }
        output += ns.substring(from: last)
        text = output
        for (entity, char) in named { text = text.replacingOccurrences(of: entity, with: char) }
        return text
    }

    private static func downscaledJPEG(_ data: Data, maxPixels: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// Reads a TikTok video page's own data (`__UNIVERSAL_DATA_FOR_REHYDRATION__` → webapp.video-detail).
/// The page is public; it's fetched as desktop Safari because the phone version is sometimes a bare
/// "open the app" page without the data. The response also sets the cookies TikTok's video server
/// asks for, kept in the shared cookie storage.
enum TikTokPage {
    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    /// TikTok's video server only answers requests that look like they come from its own page.
    static let videoHeaders = ["Referer": "https://www.tiktok.com/", "User-Agent": desktopUA]

    /// The video's data, only if the page is about this video (matching ID).
    static func item(for page: URL) async -> [String: Any]? {
        var request = URLRequest(url: page, timeoutInterval: 15)
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8),
              let start = html.range(of: #"<script[^>]+id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>"#, options: .regularExpression),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let json = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let scope = json["__DEFAULT_SCOPE__"] as? [String: Any],
              let detail = scope["webapp.video-detail"] as? [String: Any],
              let item = (detail["itemInfo"] as? [String: Any])?["itemStruct"] as? [String: Any],
              let id = item["id"] as? String, id == ReelLink.post(in: page)?.id else { return nil }
        return item
    }

    /// The playable video file's address (playAddr, else downloadAddr).
    static func videoURL(for page: URL) async -> URL? {
        guard let video = await item(for: page)?["video"] as? [String: Any] else { return nil }
        let address = [video["playAddr"] as? String, video["downloadAddr"] as? String]
            .compactMap { $0 }.first { !$0.isEmpty }
        return address.flatMap(URL.init(string:))
    }

    /// TikTok's cookies from the page visit, sent along with the video request.
    static var cookies: [HTTPCookie] {
        (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.contains("tiktok.com") }
    }
}
