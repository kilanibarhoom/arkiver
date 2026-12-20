import SwiftUI

extension Platform {
    /// Brand tint for the logo. TikTok and X are black-and-white brands, so they follow light/dark mode.
    var tint: Color {
        switch self {
        case .instagram: Color(red: 0.88, green: 0.19, blue: 0.42)
        case .youtube: Color(red: 1.0, green: 0.0, blue: 0.0)
        case .facebook: Color(red: 0.03, green: 0.40, blue: 1.0)
        case .tiktok, .x: .primary
        }
    }
}

/// The app's logo, tinted in its brand color unless a color is given.
struct PlatformLogo: View {
    let platform: Platform
    var size: CGFloat = 20
    var color: Color? = nil

    var body: some View {
        Image(platform.logo)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(color ?? platform.tint)
            .accessibilityLabel(platform.name)
    }
}
