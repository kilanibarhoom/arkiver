import SwiftUI

/// Icons (Apple's SF Symbols library) and colors for categories.
enum CategoryStyle {
    static let colors: [(key: String, color: Color)] = [
        ("red", .red), ("orange", .orange), ("yellow", .yellow), ("green", .green),
        ("mint", .mint), ("teal", .teal), ("blue", .blue), ("indigo", .indigo),
        ("purple", .purple), ("pink", .pink), ("brown", .brown), ("gray", .gray),
    ]

    static let icons: [String] = [
        "folder.fill", "star.fill", "heart.fill", "bookmark.fill", "flag.fill", "tag.fill",
        "fork.knife", "cup.and.saucer.fill", "birthday.cake.fill", "carrot.fill", "wineglass.fill", "cart.fill",
        "dumbbell.fill", "figure.run", "figure.yoga", "sportscourt.fill", "bicycle", "heart.text.square.fill",
        "airplane", "map.fill", "beach.umbrella.fill", "mountain.2.fill", "car.fill", "globe.americas.fill",
        "lightbulb.fill", "book.fill", "graduationcap.fill", "laptopcomputer", "chevron.left.forwardslash.chevron.right", "brain.head.profile",
        "face.smiling.inverse", "music.note", "film.fill", "gamecontroller.fill", "paintbrush.fill", "camera.fill",
        "tshirt.fill", "sparkles", "house.fill", "leaf.fill", "pawprint.fill", "dollarsign.circle.fill",
    ]

    static func color(_ key: String) -> Color {
        colors.first { $0.key == key }?.color ?? .blue
    }

    static func fromLegacyEmoji(_ emoji: String) -> (icon: String, color: String) {
        switch emoji {
        case "🍳": ("fork.knife", "orange")
        case "💪": ("dumbbell.fill", "green")
        case "✈️": ("airplane", "blue")
        case "😂": ("face.smiling.inverse", "yellow")
        case "💡": ("lightbulb.fill", "purple")
        default: ("folder.fill", "blue")
        }
    }

    /// Style used for reels that aren't in any category.
    static let unsorted = (name: "Unsorted", icon: "tray.fill", color: "gray")
}

extension ReelStore {
    /// Name, icon and color for a category id (nil = Unsorted).
    func style(for categoryID: UUID?) -> (name: String, icon: String, color: Color) {
        if let category = category(id: categoryID) {
            return (category.name, category.icon, CategoryStyle.color(category.color))
        }
        let u = CategoryStyle.unsorted
        return (u.name, u.icon, CategoryStyle.color(u.color))
    }
}

/// A category's icon on a rounded tinted square.
struct CategoryBadge: View {
    let icon: String
    let color: Color
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Icon + name, e.g. for menus and chips.
struct CategoryLabel: View {
    @EnvironmentObject private var store: ReelStore
    let categoryID: UUID?

    var body: some View {
        let style = store.style(for: categoryID)
        Label { Text(style.name) } icon: { Image(systemName: style.icon).foregroundStyle(style.color) }
    }
}
