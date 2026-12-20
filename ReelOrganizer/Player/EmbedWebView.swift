import SwiftUI
import WebKit

/// Plays a TikTok, Facebook or X post in a web view, full screen like a reel when it's a video.
/// - Facebook and X: the app's official embed player, inside an iframe the way a website embeds it.
///   A video in it is started and pinned over the whole view. An X post without video (text,
///   photos) stays a card, centered and clear of the player's buttons.
/// - TikTok: its normal video page, with the video pinned the same way. TikTok's embed service
///   refuses some regions outright (every request gets HTTP 429), while the normal page still plays.
struct EmbedWebView: UIViewRepresentable {
    enum Source: Equatable {
        /// An embed player URL, loaded inside an iframe.
        case embed(URL)
        /// A full page whose main video gets pinned over everything else.
        case videoPage(URL)
    }

    let source: Source

    /// Desktop Safari: the embed players serve their plain inline player to it, and TikTok's
    /// desktop page plays inline instead of pushing the app.
    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // Both run in every frame, so they reach the video inside the embed's iframe; they skip our own wrapper page.
        config.userContentController.addUserScript(
            WKUserScript(source: Self.inlineOnlyScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(
            WKUserScript(source: Self.pinVideoScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        config.userContentController.add(context.coordinator, name: "reelsLog")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = Self.desktopUA
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        switch source {
        case .embed(let url):
            webView.loadHTMLString(Self.page(embedding: url), baseURL: URL(string: "https://localhost/"))
        case .videoPage(let url):
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func page(embedding url: URL) -> String {
        let src = url.absoluteString.replacingOccurrences(of: "\"", with: "%22")
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}
        iframe{border:0;width:100%;height:100%;display:block}</style>
        </head><body>
        <iframe src="\(src)" allow="autoplay; encrypted-media; fullscreen; picture-in-picture" allowfullscreen></iframe>
        </body></html>
        """
    }

    /// Before the page's own scripts run: every video plays inline, and the page can't switch to
    /// full screen. On iPhone a video started without `playsinline` opens iOS's own full-screen
    /// player over the whole app (TikTok's page does this), hiding the reel's buttons.
    static let inlineOnlyScript = """
    (function () {
      var host = location.host;
      if (!(host.indexOf('tiktok.com') >= 0 || host.indexOf('facebook.com') >= 0
            || host.indexOf('twitter.com') >= 0 || host.indexOf('x.com') >= 0)) return;
      function inline(v) { v.setAttribute('playsinline', ''); v.setAttribute('webkit-playsinline', ''); v.playsInline = true; }
      var play = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function () { if (this.tagName === 'VIDEO') inline(this); return play.apply(this, arguments); };
      HTMLVideoElement.prototype.webkitEnterFullscreen = function () {};
      HTMLVideoElement.prototype.webkitEnterFullScreen = function () {};
      Element.prototype.requestFullscreen = function () { return Promise.resolve(); };
      Element.prototype.webkitRequestFullscreen = function () {};
      new MutationObserver(function () {
        var videos = document.querySelectorAll('video:not([playsinline])');
        for (var i = 0; i < videos.length; i++) inline(videos[i]);
      }).observe(document.documentElement, { childList: true, subtree: true });
    })();
    """

    /// In a TikTok, Facebook or X page: finds the main video (the playing one, else the first),
    /// presses the player's own play button once if it has one (X), lays the video over the whole
    /// frame, keeps it playing and looping, silences other videos, and lets a tap pause or resume.
    /// X posts get card styling first, which a pinned video then covers.
    /// Re-run every half second because these pages build themselves with scripts.
    static let pinVideoScript = """
    (function () {
      var host = location.host;
      var isX = host.indexOf('twitter.com') >= 0 || host.indexOf('x.com') >= 0;
      if (!(isX || host.indexOf('facebook.com') >= 0 || host.indexOf('tiktok.com') >= 0)) return;
      var style = document.createElement('style');
      style.textContent = 'html,body{background:#000 !important;overflow:hidden !important}';
      if (isX) {
        // A text or photo post: a card centered between the close button above and the side buttons.
        style.textContent += 'html,body{height:100% !important;margin:0 !important}'
          + 'body{display:flex !important;flex-direction:column !important;justify-content:center !important;'
          + 'padding:110px 76px 150px 12px !important;box-sizing:border-box !important}';
      }
      (document.head || document.documentElement).appendChild(style);
      var pressedPlay = false, lastReport = '';
      function report(videos) {
        var text = host + ' · ' + videos.map(function (v) {
          return (v.__reelsMain ? '*' : '') + (v.currentSrc || v.src || '-').slice(0, 60) + ' d=' + Math.round(v.duration || 0)
            + ' r=' + v.readyState + (v.paused ? ' paused' : ' playing') + ' ' + v.clientWidth + 'x' + v.clientHeight;
        }).join(' | ');
        if (text !== lastReport && window.webkit && window.webkit.messageHandlers.reelsLog) {
          lastReport = text; window.webkit.messageHandlers.reelsLog.postMessage(text);
        }
      }
      function pin() {
        var videos = Array.prototype.slice.call(document.querySelectorAll('video'));
        report(videos);
        if (!videos.length) return;
        if (isX && !pressedPlay) {
          var button = document.querySelector('[aria-label^="Play Video"], [aria-label^="Play video"], [data-testid="playButton"]');
          if (button) { pressedPlay = true; button.click(); }
        }
        // Skip decorations: TikTok's page also runs a 2-second logo animation as a <video>.
        function isDecoration(v) {
          return (v.duration > 0 && v.duration < 4) || (!v.__reelsMain && v.clientWidth > 0 && v.clientWidth < 100);
        }
        var candidates = videos.filter(function (v) { return !isDecoration(v); });
        if (!candidates.length) return;
        var main = candidates.filter(function (v) { return v.__reelsMain; })[0]
          || candidates.slice().sort(function (a, b) { return (b.duration || 1) - (a.duration || 1); })[0];
        videos.forEach(function (v) {
          if (v === main) return;
          if (v.__reelsMain) { v.__reelsMain = false; v.style.display = 'none'; }
          if (isDecoration(v)) { v.style.display = 'none'; }
          v.muted = true; if (!v.paused) v.pause();
        });
        if (!main.__reelsMain) {
          main.__reelsMain = true;
          main.setAttribute('playsinline', '');
          if (!main.__reelsTap) main.__reelsTap = true, main.addEventListener('click', function (e) {
            e.stopPropagation(); e.preventDefault();
            if (main.paused) { main.__userPaused = false; main.play(); } else { main.__userPaused = true; main.pause(); }
          }, true);
        }
        main.loop = true;
        // A fixed element is placed relative to the nearest transformed ancestor, so clear those.
        for (var el = main.parentElement; el && el !== document.body; el = el.parentElement) {
          el.style.transform = 'none'; el.style.filter = 'none'; el.style.contain = 'none';
        }
        var s = main.style;
        s.position = 'fixed'; s.left = '0'; s.top = '0'; s.width = '100vw'; s.height = '100vh';
        s.maxWidth = 'none'; s.maxHeight = 'none'; s.objectFit = 'contain'; s.background = '#000';
        s.zIndex = '2147483647'; s.transform = 'none'; s.visibility = 'visible'; s.opacity = '1';
        // Pages clip or box their video in ways styles alone can't undo (X clips it to the card even
        // when it reports full size), so the video always moves into a full-screen layer of our own.
        {
          var layer = document.getElementById('__reelsLayer');
          if (!layer) {
            layer = document.createElement('div');
            layer.id = '__reelsLayer';
            layer.style.cssText = 'position:fixed;left:0;top:0;width:100vw;height:100vh;z-index:2147483647;background:#000';
            document.documentElement.appendChild(layer);
          }
          if (main.parentNode !== layer) layer.appendChild(main);
        }
        if (main.paused && !main.__userPaused) { main.play().catch(function () {}); }
      }
      setInterval(pin, 500);
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        /// What the page script saw (which videos, their length and state), for Documents/diagnostics.log.
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let text = message.body as? String { Diagnostics.log("web video · \(text)") }
        }

        @MainActor
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
            // Keep the player in place: no App Store pages or jumps into other apps from inside the page.
            if let host = url.host, host.contains("apps.apple.com") || host.contains("itunes.apple.com") { return .cancel }
            return ["https", "http", "about", "blob", "data"].contains(scheme) ? .allow : .cancel
        }

        /// iOS can unload the page while the app is in the background; load it again.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
    }
}
