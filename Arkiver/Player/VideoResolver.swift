import Foundation
import WebKit
import AVFoundation

/// What a saved link points to.
enum ReelMedia: Sendable, Equatable {
    case video(URL)
    case photo(URL)
}

/// Finds the playable video file (.mp4 on Instagram's CDN) behind a reel link,
/// or the image for a photo post.
///
/// Speed:
/// - Found links are saved on disk until Instagram's own expiry stamp on them (`oe`, usually ~1–2 days),
///   so reopening the app or a category plays straight away with no lookup.
/// - The route that worked for each reel (embed page or full page) is remembered, so reels that need
///   a login skip the embed page next time.
/// - For a reel not seen before, the embed page and (when signed in) the full page are fetched at the
///   same time and the first one with this reel's video wins.
/// - Prefetching runs three lookups at a time and covers the whole category you open.
///
/// Every step has a time limit, so a lookup always ends (at most ~20 s) instead of spinning forever.
@MainActor
final class VideoResolver {
    static let shared = VideoResolver()

    private struct Stored: Codable {
        var kind: String      // "video" or "photo"
        var url: URL
        var expires: Date
    }

    private var stored: [String: Stored] = [:]
    /// Which page worked last time for each reel: "embed" or "page". Kept after links expire.
    private var routes: [String: String] = [:]
    private var inFlight: [String: Task<(ReelMedia, String)?, Never>] = [:]
    private var assets: [URL: AVURLAsset] = [:]
    /// Reels Instagram wouldn't give a video for, remembered briefly so the app doesn't ask again and again.
    private var unavailable: [String: (signedIn: Bool, at: Date)] = [:]

    private var prefetchQueue: [(reel: SavedReel, signedIn: Bool)] = []
    private var prefetchWorkers = 0
    private let maxPrefetchWorkers = 3

    private let cacheFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("media-cache.json")
    private var saveScheduled = false

    private struct CacheFile: Codable {
        var stored: [String: Stored]
        var routes: [String: String]
    }

    init() {
        if let data = try? Data(contentsOf: cacheFile),
           let file = try? JSONDecoder().decode(CacheFile.self, from: data) {
            stored = file.stored.filter { $0.value.expires > Date() }
            routes = file.routes
        }
    }

    private func key(_ reel: SavedReel) -> String { ReelLink.identity(of: reel.url) }

    /// When a CDN link stops working: Instagram's `oe` parameter is a hex Unix time, TikTok's
    /// `expire` a decimal one. Keep a 15-minute margin; links without one are kept for 20 minutes.
    private static func expiry(of url: URL) -> Date {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let oe = items.first(where: { $0.name == "oe" })?.value, let seconds = UInt64(oe, radix: 16) {
            return Date(timeIntervalSince1970: TimeInterval(seconds)).addingTimeInterval(-15 * 60)
        }
        if let expire = items.first(where: { $0.name == "expire" })?.value, let seconds = TimeInterval(expire) {
            return Date(timeIntervalSince1970: seconds).addingTimeInterval(-15 * 60)
        }
        return Date().addingTimeInterval(20 * 60)
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            saveScheduled = false
            let file = CacheFile(stored: stored.filter { $0.value.expires > Date() }, routes: routes)
            if let data = try? JSONEncoder().encode(file) { try? data.write(to: cacheFile, options: .atomic) }
        }
    }

    // MARK: Prefetch

    /// Looks up these reels' videos in the background and starts buffering them,
    /// three at a time, in the order given (put the reels about to be seen first).
    func prefetch(_ reels: [SavedReel], signedIn: Bool) {
        // Only Instagram videos are read directly; the other apps play in their own embed page.
        let reels = reels.filter { $0.platform == .instagram || $0.platform == .tiktok }
        let ids = Set(reels.map(\.id))
        prefetchQueue.removeAll { ids.contains($0.reel.id) }
        prefetchQueue.insert(contentsOf: reels.map { ($0, signedIn) }, at: 0)
        if prefetchQueue.count > 80 { prefetchQueue.removeLast(prefetchQueue.count - 80) }
        while prefetchWorkers < maxPrefetchWorkers, !prefetchQueue.isEmpty {
            prefetchWorkers += 1
            Task {
                while !prefetchQueue.isEmpty {
                    let next = prefetchQueue.removeFirst()
                    if case .video(let url) = await media(for: next.reel, signedIn: next.signedIn) {
                        let asset = asset(for: url)
                        _ = await firstOf(timeout: .seconds(8)) { try? await asset.load(.isPlayable) }
                    }
                }
                prefetchWorkers -= 1
            }
        }
    }

    /// A shared asset per video, so a prefetched one is already warmed up when played.
    func asset(for url: URL) -> AVURLAsset {
        if let existing = assets[url] { return existing }
        var options: [String: Any] = [:]
        if url.host?.contains("tiktok") == true {
            // TikTok's video server refuses requests without the page's cookies and a TikTok Referer.
            options[AVURLAssetHTTPCookiesKey] = TikTokPage.cookies
            options["AVURLAssetHTTPHeaderFieldsKey"] = TikTokPage.videoHeaders
        }
        let asset = AVURLAsset(url: url, options: options)
        assets[url] = asset
        if assets.count > 30, let oldest = assets.keys.first(where: { $0 != url }) { assets[oldest] = nil }
        return asset
    }

    /// Forget a reel's saved link, e.g. because it stopped working.
    func invalidate(_ reel: SavedReel) {
        if let old = stored[key(reel)] { assets[old.url] = nil }
        stored[key(reel)] = nil
        scheduleSave()
    }

    /// Forget everything about these reels (pull to refresh).
    func refresh(_ reels: [SavedReel]) {
        for reel in reels {
            invalidate(reel)
            unavailable[key(reel)] = nil
        }
    }

    // MARK: Lookup

    func media(for reel: SavedReel, signedIn: Bool) async -> ReelMedia? {
        guard reel.platform == .instagram || reel.platform == .tiktok else { return nil }
        let key = key(reel)
        if let saved = stored[key], saved.expires > Date() {
            return saved.kind == "photo" ? .photo(saved.url) : .video(saved.url)
        }
        if let miss = unavailable[key], miss.signedIn == signedIn, Date().timeIntervalSince(miss.at) < 180 { return nil }
        // If a prefetch is already looking this reel up, wait for it instead of starting again.
        if let running = inFlight[key] { return await running.value?.0 }
        let started = Date()
        Diagnostics.log("lookup start \(key) · signedIn=\(signedIn) · route=\(routes[key] ?? "?")")
        let task = Task { await firstOf(timeout: .seconds(20)) { await self.lookUp(reel, signedIn: signedIn) } }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        let outcome: String = switch result?.0 {
        case .video(let url)?: "video \(url.lastPathComponent.prefix(10)) via \(result?.1 ?? "")"
        case .photo?: "photo"
        case nil: "NONE"
        }
        Diagnostics.log("lookup end \(key) · \(outcome) · \(Int(Date().timeIntervalSince(started) * 1000))ms")
        guard let (media, route) = result else {
            unavailable[key] = (signedIn, Date())
            return nil
        }
        routes[key] = route
        switch media {
        case .video(let url): stored[key] = Stored(kind: "video", url: url, expires: Self.expiry(of: url))
        case .photo(let url): stored[key] = Stored(kind: "photo", url: url, expires: Self.expiry(of: url))
        }
        scheduleSave()
        return media
    }

    /// What one page offered for this reel.
    private enum PageResult { case video(URL), photo(URL), nothing }

    private func lookUp(_ reel: SavedReel, signedIn: Bool) async -> (ReelMedia, String)? {
        if reel.platform == .tiktok {
            // The video file's address from TikTok's public video page (its embed service is blocked in some regions).
            var page = ReelLink.normalized(reel.url)
            if !ReelLink.hasPostID(page), let resolved = await ReelMetadataFetcher.resolve(page) { page = resolved }
            return await TikTokPage.videoURL(for: page).map { (.video($0), "page") }
        }
        let base = await canonical(reel.url)
        let code = ReelLink.shortcode(in: base)?.code
        let isPhotoPostLink = ReelLink.shortcode(in: base)?.kind == "p"
        let embed = base.appendingPathComponent("embed/captioned", isDirectory: true)
        let cookies = signedIn
            ? (await firstOf(timeout: .seconds(3)) {
                await WKWebsiteDataStore.default().httpCookieStore.allCookies()
              } ?? []).filter { $0.domain.contains("instagram.com") }
            : []

        // The embed page: one post per page, works without a login.
        let readEmbed: () async -> PageResult = {
            guard let html = await self.fetchHTML(embed, cookies: cookies) else { return .nothing }
            if let video = ReelPageParser.videoURL(inHTML: html, shortcode: code) { return .video(video) }
            // Only /p/ posts can be photos: Instagram's embed for some reels shows just a still image.
            let isVideoPost = html.range(of: #"is_video\\*"?\s*:\s*true"#, options: .regularExpression) != nil
            if isPhotoPostLink, !isVideoPost, ReelPageParser.pageIsAbout(code, html: html),
               let photo = ReelPageParser.photoURL(inHTML: html) {
                return .photo(photo)
            }
            return .nothing
        }
        // Signed in: the full reel page. It also lists other suggested reels,
        // so only a video tied to this reel's own code is accepted.
        let readPage: () async -> PageResult = {
            guard let html = await self.fetchHTML(base, cookies: cookies),
                  let video = ReelPageParser.videoURL(inHTML: html, shortcode: code) else { return .nothing }
            return .video(video)
        }

        let k = key(reel)
        if !signedIn {
            switch await readEmbed() {
            case .video(let url): return (.video(url), "embed")
            case .photo(let url): return (.photo(url), "embed")
            case .nothing: return nil
            }
        }

        if routes[k] == "page" {
            // Known to need the full page (e.g. the owner turned off embedding): skip the embed page.
            if case .video(let url) = await readPage() { return (.video(url), "page") }
        } else if routes[k] == "embed" {
            switch await readEmbed() {
            case .video(let url): return (.video(url), "embed")
            case .photo(let url): return (.photo(url), "embed")
            case .nothing: break
            }
            if case .video(let url) = await readPage() { return (.video(url), "page") }
        } else {
            // Not seen before: ask both pages at once and take the first with this reel's video.
            let first: (ReelMedia, String)? = await withTaskGroup(of: (PageResult, String).self) { group in
                group.addTask { (await readEmbed(), "embed") }
                group.addTask { (await readPage(), "page") }
                var photoFallback: URL?
                for await (result, route) in group {
                    switch result {
                    case .video(let url):
                        group.cancelAll()
                        return (.video(url), route)
                    case .photo(let url): photoFallback = url
                    case .nothing: break
                    }
                }
                return photoFallback.map { (.photo($0), "embed") }
            }
            if let first { return first }
        }

        // Last resort: let Instagram's scripts build the page, then read it the same verified way.
        Diagnostics.log("hidden reader \(code ?? "?")")
        let reader = HiddenPageReader(url: base, shortcode: code)
        let found = await reader.read()
        withExtendedLifetime(reader) {}
        return found.map { (.video($0), "page") }
    }

    private var canonicalCache: [URL: URL] = [:]

    /// The reel's clean address (https://www.instagram.com/reel/CODE/), following /share/ redirects.
    func canonicalURL(for reel: SavedReel) async -> URL {
        await canonical(reel.url)
    }

    /// Follows instagram.com/share/… redirects to the reel's real address.
    private func canonical(_ url: URL) async -> URL {
        let normalized = ReelLink.normalized(url)
        guard ReelLink.shortcode(in: normalized) == nil else { return normalized }
        if let known = canonicalCache[url] { return known }
        var request = URLRequest(url: normalized, timeoutInterval: 8)
        request.setValue(ReelMetadataFetcher.safariUA, forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await URLSession.shared.data(for: request), let final = response.url else {
            return normalized
        }
        let resolved = ReelLink.normalized(final)
        if ReelLink.shortcode(in: resolved) != nil { canonicalCache[url] = resolved }
        return resolved
    }

    private func fetchHTML(_ page: URL, cookies: [HTTPCookie]) async -> String? {
        var request = URLRequest(url: page, timeoutInterval: 8)
        request.setValue(ReelMetadataFetcher.safariUA, forHTTPHeaderField: "User-Agent")
        for (key, value) in HTTPCookie.requestHeaderFields(with: cookies) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let started = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let html = String(data: data, encoding: .utf8)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = html ?? ""
            Diagnostics.log("fetch \(page.path) · status=\(status) · bytes=\(data.count) · \(Int(Date().timeIntervalSince(started) * 1000))ms"
                + " · video_url=\(text.contains("video_url")) · is_video=\(text.range(of: #"is_video\\*"?\s*:\s*true"#, options: .regularExpression) != nil)"
                + " · image=\(text.contains("EmbeddedMediaImage")) · login=\(text.contains("/accounts/login") && !text.contains("EmbeddedMedia"))"
                + " · final=\(response.url?.path ?? "-")")
            return html
        } catch {
            Diagnostics.log("fetch \(page.path) · ERROR \(error.localizedDescription) · \(Int(Date().timeIntervalSince(started) * 1000))ms")
            return nil
        }
    }

}

/// Loads a page in an invisible web view, lets Instagram's scripts run, and reads this reel's
/// video URL from the resulting HTML using the same code-verified extraction.
@MainActor
private final class HiddenPageReader: NSObject, WKNavigationDelegate {
    private let url: URL
    private let shortcode: String?

    init(url: URL, shortcode: String?) {
        self.url = url
        self.shortcode = shortcode
    }

    func read(timeout: Duration = .seconds(10)) async -> URL? {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 360, height: 640), configuration: config)
        webView.customUserAgent = ReelMetadataFetcher.safariUA
        webView.navigationDelegate = self
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        // Web views only run normally while in a window.
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        window?.insertSubview(webView, at: 0)
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.removeFromSuperview()
        }
        webView.load(URLRequest(url: url))

        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(700))
            if Task.isCancelled { return nil }
            // A suspended or stalled page can leave evaluateJavaScript hanging, so give each try 2 s.
            let html = await firstOf(timeout: .seconds(2)) {
                try? await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
            }
            if let html, let found = ReelPageParser.videoURL(inHTML: html, shortcode: shortcode) {
                return found
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Redirects and frames are fine; a click that would leave the page is not.
        guard action.targetFrame?.isMainFrame == true else { return .allow }
        return action.navigationType == .linkActivated ? .cancel : .allow
    }
}

/// Runs `operation` but gives up after `timeout`, returning nil.
/// Unlike a task group, it returns on time even if the operation ignores cancellation and never finishes.
@MainActor
func firstOf<T>(timeout: Duration, _ operation: @escaping @MainActor () async -> T?) async -> T? {
    await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        var finished = false
        let finish: @MainActor (T?) -> Void = { value in
            guard !finished else { return }
            finished = true
            continuation.resume(returning: value)
        }
        let work = Task { @MainActor in finish(await operation()) }
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            work.cancel()
            finish(nil)
        }
    }
}
