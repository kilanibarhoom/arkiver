import SwiftUI
import AVFoundation

/// Full-screen, swipe-up-for-the-next-one player, like Instagram's Reels tab.
struct ReelsFeedView: View {
    @EnvironmentObject private var store: ReelStore
    @EnvironmentObject private var session: InstagramSession
    @Environment(\.dismiss) private var dismiss
    let reelIDs: [UUID]
    private let startID: UUID
    @State private var currentID: UUID?
    /// Hidden until the feed is scrolled to the tapped reel, so it never flashes (or plays) the wrong one.
    @State private var positioned = false
    /// Where you are in the feed, so deleting the current reel can land on its neighbour.
    @State private var lastIndex = 0
    @AppStorage("playerMuted") private var muted = false

    init(reelIDs: [UUID], startID: UUID) {
        self.reelIDs = reelIDs
        self.startID = startID
        _currentID = State(initialValue: startID)
    }

    /// Read live from the store, so a deleted reel drops out of the feed.
    private var reels: [SavedReel] {
        reelIDs.compactMap { id in store.library.reels.first { $0.id == id } }
    }

    /// Start looking up the next couple of videos before you swipe to them.
    private func prefetchAround(_ id: UUID?) {
        let all = reels
        guard let id, let index = all.firstIndex(where: { $0.id == id }) else { return }
        let upcoming = all[index...].prefix(3) + all[..<index].suffix(1)
        VideoResolver.shared.prefetch(Array(upcoming), signedIn: session.isSignedIn)
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(reels) { reel in
                    ReelPage(reel: reel, isActive: positioned && currentID == reel.id, muted: muted)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(reel.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $currentID)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .opacity(positioned ? 1 : 0)
        .task {
            // SwiftUI sometimes ignores the starting scroll position and stays on the first reel,
            // so jump to the tapped reel explicitly once the pages are laid out, then show the feed.
            for attempt in 0..<4 {
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 16 : 60))
                proxy.scrollTo(startID, anchor: .top)
            }
            currentID = startID
            positioned = true
        }
        }
        .background(Color.black)
        .overlay(alignment: .top) {
            HStack {
                CircleButton(systemName: "xmark", label: "Close") { dismiss() }
                Spacer()
                CircleButton(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                             label: muted ? "Unmute" : "Mute") { muted.toggle() }
            }
            .padding(.horizontal, 16)
        }
        .statusBarHidden()
        .onChange(of: currentID) { _, id in
            if let id, let index = reels.firstIndex(where: { $0.id == id }) { lastIndex = index }
            prefetchAround(id)
        }
        .onChange(of: reels.map(\.id)) { _, ids in
            guard !ids.isEmpty else { dismiss(); return }
            // The reel on screen was deleted: move to the one that took its place (or the new last one).
            if let current = currentID, !ids.contains(current) {
                currentID = ids[min(lastIndex, ids.count - 1)]
            }
        }
        .onAppear {
            if let id = currentID, let index = reels.firstIndex(where: { $0.id == id }) { lastIndex = index }
            prefetchAround(currentID)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
    }
}

/// One reel: the video (or Instagram's own viewer if the video couldn't be found), plus caption and actions.
private struct ReelPage: View {
    @EnvironmentObject private var store: ReelStore
    @EnvironmentObject private var session: InstagramSession
    @Environment(\.openURL) private var openURL
    let reel: SavedReel
    let isActive: Bool
    let muted: Bool

    @StateObject private var player = LoopingPlayer()
    @State private var state: LoadState = .loading
    @State private var editing = false
    @State private var confirmingDelete = false

    @State private var retried = false
    @State private var debugVideoTag = "-"
    @State private var debugPlayingCount = 0
    private var debugState: String {
        switch state {
        case .loading: "loading"
        case .video: player.failed ? "video-FAILED" : (player.isBuffering ? "buffering" : (player.isPaused ? "paused" : "playing"))
        case .photo: "photo"
        case .web: "web"
        case .needsSignIn: "needs-sign-in"
        }
    }

    enum LoadState: Equatable { case loading, video, photo(URL), web(URL), needsSignIn(URL) }
    @State private var showingSignIn = false

    private var current: SavedReel { store.library.reels.first { $0.id == reel.id } ?? reel }

    var body: some View {
        ZStack {
            Color.black
            switch state {
            case .loading:
                // Color.clear + overlay keeps the fill-cropped thumbnail from widening the page.
                Color.clear
                    .overlay { ReelThumbnail(reel: current).blur(radius: 12).opacity(0.6) }
                    .clipped()
                ProgressView().tint(.white).controlSize(.large)
            case .video:
                PlayerLayerView(player: player.player)
                    .contentShape(Rectangle())
                    .onTapGesture { player.togglePause() }
                if player.isBuffering && !player.isPaused {
                    ProgressView().tint(.white).controlSize(.large).allowsHitTesting(false)
                }
                if player.isPaused {
                    Image(systemName: "play.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.white.opacity(0.85))
                        .shadow(radius: 6)
                        .allowsHitTesting(false)
                }
            case .photo(let url):
                Color.clear
                    .overlay { ReelThumbnail(reel: current).blur(radius: 30).opacity(0.5) }
                    .clipped()
                    .overlay {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                        } else if phase.error != nil {
                            Color.clear.overlay { ReelThumbnail(reel: current) }.clipped()
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                }
            case .web(let page):
                // The app's own player page: TikTok/Facebook/X embeds, or Instagram's page when its video couldn't be read.
                // Only the reel on screen gets a live page, so embeds don't all play at once.
                if isActive {
                    if current.platform == .instagram {
                        InstagramWebView(url: page)
                            .padding(.vertical, 90)
                    } else {
                        // Full screen: videos sit under the buttons like Instagram reels; X cards space themselves.
                        EmbedWebView(source: current.platform == .tiktok ? .videoPage(page) : .embed(page))
                            .ignoresSafeArea()
                    }
                } else {
                    Color.clear
                        .overlay { ReelThumbnail(reel: current).blur(radius: 12).opacity(0.6) }
                        .clipped()
                }
            case .needsSignIn(let page):
                UnavailableCard(reel: current, signIn: { showingSignIn = true }, openInInstagram: { openURL(page) })
            }
        }
        .overlay(alignment: .bottom) { captionBar }
        .overlay(alignment: .top) {
            // Test-only label (launch with -debugOverlay): which reel this page is, its state, and the video it got.
            if DebugFlags.overlay {
                Text("\(ReelLink.shortcode(in: current.url)?.code ?? "?") · \(debugState) · \(isActive ? "ACTIVE" : "idle") · vid:\(debugVideoTag) · playing:\(debugPlayingCount)")
                    .font(.caption2.monospaced())
                    .padding(4)
                    .background(.black.opacity(0.7))
                    .foregroundStyle(.green)
                    .padding(.top, 60)
                    .accessibilityIdentifier("debug-\(reel.id.uuidString)")
                    .task {
                        while !Task.isCancelled {
                            debugPlayingCount = LoopingPlayer.playingCount
                            try? await Task.sleep(for: .milliseconds(300))
                        }
                    }
            }
        }
        .overlay(alignment: .bottomTrailing) { sideButtons }
        .overlay(alignment: .bottom) {
            if state == .video {
                GeometryReader { geo in
                    Rectangle().fill(.white.opacity(0.9))
                        .frame(width: geo.size.width * player.progress, height: 2)
                }
                .frame(height: 2)
                .padding(.bottom, 34)
            }
        }
        .task(id: reel.id) { await load() }
        // Playback is decided here, never inside the async load(): that runs on an old copy of this view,
        // whose isActive can be stale (it caused reels to sit paused after opening).
        .onChange(of: isActive) { _, _ in syncPlayback() }
        .onChange(of: state) { _, _ in syncPlayback() }
        .onAppear { syncPlayback() }
        .onChange(of: muted) { _, value in player.player.isMuted = value }
        .onChange(of: player.failed) { _, failed in if failed { Task { await recover() } } }
        .onDisappear { player.pause() }
        .sheet(isPresented: $editing) { EditReelView(reel: current) }
        .sheet(isPresented: $showingSignIn, onDismiss: {
            Task {
                await session.refresh()
                if session.isSignedIn { retried = false; VideoResolver.shared.invalidate(current); state = .loading; await load() }
            }
        }) { InstagramSignInView().environmentObject(session) }
        .confirmationDialog("Delete this reel?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                player.pause()
                store.delete(current)
            }
        } message: {
            Text("It's removed from this app only. Nothing changes on Instagram.")
        }
    }

    /// Plays only the reel that's on screen; everything else stays paused.
    private func syncPlayback() {
        guard state == .video else { return }
        isActive ? player.play() : player.pause()
    }

    private func load() async {
        guard state == .loading else { return }
        if current.platform != .instagram {
            // Follow a short link once so the embed has a post ID, then use the app's own embed player.
            var link = current.url
            if !ReelLink.hasPostID(link), let resolved = await ReelMetadataFetcher.resolve(link) {
                link = resolved
                var fixed = current
                fixed.url = resolved
                store.update(fixed)
            }
            if current.platform == .tiktok {
                // Native player with the video file from TikTok's page; its web page if that fails.
                if case .video(let url)? = await VideoResolver.shared.media(for: current, signedIn: false) {
                    debugVideoTag = String(url.lastPathComponent.prefix(10))
                    player.load(VideoResolver.shared.asset(for: url), muted: muted)
                    state = .video
                } else {
                    state = .web(ReelLink.normalized(link))
                }
                return
            }
            // Facebook and X use their embed players.
            state = .web(ReelLink.embedURL(for: link) ?? link)
            return
        }
        // Save the clean /reel/CODE/ link if this one was a /share/ link or another shape.
        let page = await VideoResolver.shared.canonicalURL(for: current)
        if page != current.url, ReelLink.shortcode(in: page) != nil {
            var fixed = current
            fixed.url = page
            store.update(fixed)
        }
        switch await VideoResolver.shared.media(for: current, signedIn: session.isSignedIn) {
        case .video(let url)?:
            debugVideoTag = String(url.lastPathComponent.prefix(10))
            player.load(VideoResolver.shared.asset(for: url), muted: muted)
            state = .video  // .onChange(of: state) starts playback with the current isActive
        case .photo(let url)?:
            state = .photo(url)
        case nil:
            // Instagram withholds many reels' video from signed-out viewers (and its embed page then
            // just says "link may be broken"), so offer sign-in instead of a broken page.
            Diagnostics.log("unavailable \(ReelLink.shortcode(in: page)?.code ?? "?") · signedIn=\(session.isSignedIn)")
            state = session.isSignedIn ? .web(page) : .needsSignIn(page)
        }
    }

    /// The video failed or never started (often an expired link): look it up fresh once, then fall back to Instagram's viewer.
    private func recover() async {
        Diagnostics.log("player failed \(ReelLink.shortcode(in: current.url)?.code ?? "?") · retried=\(retried) · \(player.failureReason)")
        player.stop()
        guard !retried else {
            let page = ReelLink.normalized(current.url)
            if current.platform != .instagram {
                state = .web(page)  // TikTok's own page
            } else {
                state = session.isSignedIn ? .web(page) : .needsSignIn(page)
            }
            return
        }
        retried = true
        VideoResolver.shared.invalidate(current)
        state = .loading
        await load()
    }

    private var captionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.category(id: current.categoryID) != nil {
                let style = store.style(for: current.categoryID)
                Label(style.name, systemImage: style.icon)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            if !current.note.isEmpty {
                Text(current.note).font(.subheadline.weight(.semibold))
            }
            if let title = current.title {
                Text(title).font(.footnote).lineLimit(3).opacity(0.9)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 16)
        .padding(.trailing, 80)
        .padding(.bottom, 48)
        .padding(.top, 60)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }

    private var sideButtons: some View {
        VStack(spacing: 22) {
            Menu {
                ForEach(store.categories(for: current.platform)) { category in
                    Button { store.move(current, to: category.id) } label: { Label(category.name, systemImage: category.icon) }
                        .disabled(category.id == current.categoryID)
                }
            } label: {
                SideIcon(systemName: "folder", label: "Move")
            }
            Button { editing = true } label: { SideIcon(systemName: "square.and.pencil", label: "Note") }
            ShareLink(item: current.url) { SideIcon(systemName: "paperplane", label: "Share") }
            Button { openURL(current.url) } label: { SideIcon(systemName: "arrow.up.forward.app", label: current.platform.name) }
            Button { confirmingDelete = true } label: { SideIcon(systemName: "trash", label: "Delete") }
        }
        .padding(.trailing, 12)
        .padding(.bottom, 60)
    }
}

/// Shown when Instagram won't hand out this reel's video to a signed-out viewer.
private struct UnavailableCard: View {
    let reel: SavedReel
    let signIn: () -> Void
    let openInInstagram: () -> Void

    var body: some View {
        ZStack {
            Color.clear
                .overlay { ReelThumbnail(reel: reel).blur(radius: 18).opacity(0.45) }
                .clipped()
            VStack(spacing: 16) {
                Image(systemName: "lock.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.white.opacity(0.9))
                Text("Instagram only plays this reel for signed-in viewers")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text("Sign in once and it plays here, along with other reels like it.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                Button(action: signIn) {
                    Label("Sign in to Instagram", systemImage: "person.crop.circle")
                        .font(.headline)
                        .frame(maxWidth: 250)
                        .padding(.vertical, 12)
                        .background(Color.white, in: Capsule())
                        .foregroundStyle(.black)
                }
                Button(action: openInInstagram) {
                    Label("Open in Instagram", systemImage: "arrow.up.forward.app")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }
            .foregroundStyle(.white)
            .padding(.leading, 28)
            .padding(.trailing, 84)  // clear of the side buttons
        }
    }
}

private struct SideIcon: View {
    let systemName: String
    let label: String
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemName).font(.system(size: 26, weight: .semibold))
            Text(label).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 3)
        .accessibilityElement(children: .combine)
    }
}

private struct CircleButton: View {
    let systemName: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.35), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// A looping AVPlayer with pause state, progress, buffering and failure detection.
@MainActor
final class LoopingPlayer: ObservableObject {
    let player = AVQueuePlayer()
    /// Every live player, so a test build can check that only one plays at a time.
    private static let all = NSHashTable<LoopingPlayer>.weakObjects()
    static var playingCount: Int { all.allObjects.filter { $0.player.rate != 0 }.count }
    init() { Self.all.add(self) }
    @Published private(set) var isPaused = false
    @Published private(set) var isBuffering = false
    @Published private(set) var progress: CGFloat = 0
    /// Set when the video can't be played, or hasn't started after 15 s of trying.
    @Published private(set) var failed = false
    private(set) var failureReason = ""
    private var looper: AVPlayerLooper?
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var watchdog: Task<Void, Never>?
    private var hasStarted = false

    func load(_ asset: AVURLAsset, muted: Bool) {
        stop()
        failed = false
        hasStarted = false
        let item = AVPlayerItem(asset: asset)
        // Start after a short buffer instead of waiting to buffer a lot: reels are short.
        item.preferredForwardBufferDuration = 2
        looper = AVPlayerLooper(player: player, templateItem: item)
        player.isMuted = muted
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let duration = self.player.currentItem?.duration.seconds,
                      duration.isFinite, duration > 0 else { return }
                if time.seconds > 0.05 { self.hasStarted = true }
                self.progress = CGFloat(time.seconds / duration)
            }
        }
        observations = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                Task { @MainActor in self?.isBuffering = waiting }
            },
            looper!.observe(\.status, options: [.new]) { [weak self] looper, _ in
                let didFail = looper.status == .failed
                let reason = looper.error?.localizedDescription ?? "looper failed"
                Task { @MainActor in if didFail { self?.failureReason = reason; self?.failed = true } }
            },
            player.observe(\.currentItem?.status, options: [.new]) { [weak self] player, _ in
                let didFail = player.currentItem?.status == .failed
                let reason = player.currentItem?.error.map { "\(($0 as NSError).domain) \(($0 as NSError).code) \($0.localizedDescription)" } ?? "item failed"
                Task { @MainActor in if didFail { self?.failureReason = reason; self?.failed = true } }
            },
        ]
    }

    func play() {
        player.play()
        isPaused = false
        // If nothing has played after 15 s of trying, treat it as failed.
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled, !self.isPaused, !self.hasStarted else { return }
            self.failureReason = "watchdog: no playback after 15s · buffering=\(self.isBuffering) · status=\(self.player.currentItem?.status.rawValue ?? -1)"
            self.failed = true
        }
    }

    func pause() {
        player.pause()
        isPaused = true
        watchdog?.cancel()
    }

    func togglePause() { isPaused ? play() : pause() }

    func stop() {
        watchdog?.cancel()
        observations = []
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        looper?.disableLooping()
        looper = nil
        player.pause()
        player.removeAllItems()
        progress = 0
        isBuffering = false
    }
}

/// Shows an AVPlayer filling the screen (cropped like Instagram).
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PlayerUIView, context: Context) {}

    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

enum DebugFlags {
    static let overlay = ProcessInfo.processInfo.arguments.contains("-debugOverlay")
}
