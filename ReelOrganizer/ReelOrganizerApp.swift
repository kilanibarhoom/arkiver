import SwiftUI

@main
struct ReelOrganizerApp: App {
    @StateObject private var store = ReelStore()
    @StateObject private var session = InstagramSession()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .environmentObject(session)
                .task { await refreshAll() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Reels saved from the share sheet land in the shared file while we're in the background.
            if phase == .active { Task { await refreshAll() } }
        }
    }

    private func refreshAll() async {
        store.reload()
        await session.refresh()
        Diagnostics.snapshotLibrary(from: store.fileURL)
        Diagnostics.log("app active · reels=\(store.library.reels.count) · signedIn=\(session.isSignedIn)")
        // Warm the top reels of every category, the ones most likely to be tapped first.
        let tops = (store.categories.map(\.id) + [nil]).flatMap { store.reels(in: $0).prefix(2) }
        VideoResolver.shared.prefetch(Array(tops), signedIn: session.isSignedIn)
        await store.fillMissingMetadata(cookies: await session.instagramCookies())
    }
}
