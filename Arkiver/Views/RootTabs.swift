import SwiftUI

/// One tab per app, shown as its logo only. Each tab is the home screen filtered to that app's reels.
struct RootTabs: View {
    @AppStorage("selectedPlatform") private var selected: Platform = .instagram

    var body: some View {
        TabView(selection: $selected) {
            ForEach(Platform.allCases) { platform in
                HomeView(platform: platform)
                    .tabItem {
                        Image(platform.logo)
                            .renderingMode(.template)
                            .accessibilityLabel(platform.name)
                    }
                    .tag(platform)
            }
        }
    }
}
