import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Caption and preview image read from a reel's public page (its og:title / og:image tags).
struct ReelMetadata {
    var title: String?
    var thumbnailJPEG: Data?
    /// The reel's real address, when the saved link was a redirect (e.g. instagram.com/share/…).
    var canonicalURL: URL?
}

enum ReelMetadataFetcher {
    static let safariUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// - Parameter cookies: Instagram cookies from the in-app sign-in, so reels that need a login also work.
    static func fetch(_ url: URL, cookies: [HTTPCookie] = []) async -> ReelMetadata? {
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
        if let finalURL = response.url, finalURL.path != url.path,
           ReelLink.label(for: finalURL) != (finalURL.host ?? "") {
            result.canonicalURL = ReelLink.normalized(finalURL)
        }
        result.title = metaContent("og:title", in: html).map(cleanTitle)
        if let imageString = metaContent("og:image", in: html),
           let imageURL = URL(string: imageString),
           let (imageData, _) = try? await URLSession.shared.data(from: imageURL) {
            result.thumbnailJPEG = downscaledJPEG(imageData, maxPixels: 540)
        }
        return (result.title == nil && result.thumbnailJPEG == nil) ? nil : result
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
