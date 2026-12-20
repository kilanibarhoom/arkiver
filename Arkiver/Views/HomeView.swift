import SwiftUI

struct HomeView: View {
    /// The tab this home screen belongs to: only this app's reels are shown.
    let platform: Platform
    @EnvironmentObject private var store: ReelStore
    @EnvironmentObject private var session: InstagramSession
    @State private var showingSignIn = false
    @State private var search = ""
    @State private var showingNewCategory = false
    @State private var showingAddLink = false
    @State private var editingCategory: ReelCategory?
    @State private var deletingCategory: ReelCategory?

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !store.isShared {
                        Label("Sharing isn't set up: reels shared from other apps won't appear here. Check the App Group in Signing & Capabilities.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if search.isEmpty {
                        if !store.library.reels.contains(where: { $0.platform == platform }) { HowToCard(platform: platform) }
                        categoryGrid
                    } else {
                        searchResults
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .navigationTitle(platform.name)
            .searchable(text: $search, prompt: "Search \(platform.name) reels")
            .navigationDestination(for: CategoryRoute.self) { route in
                CategoryReelsView(categoryID: route.id, platform: route.platform)
            }
            .toolbar {
                // Signing in only matters for Instagram, whose videos the app reads directly.
                if platform == .instagram {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        if session.isSignedIn {
                            Label("Signed in to Instagram", systemImage: "checkmark.circle")
                            Button(role: .destructive) { Task { await session.signOut() } } label: {
                                Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        } else {
                            Button { showingSignIn = true } label: { Label("Sign in to Instagram", systemImage: "person.crop.circle") }
                        }
                    } label: {
                        Image(systemName: session.isSignedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                    }
                    .accessibilityLabel("Instagram account")
                }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showingAddLink = true } label: { Label("Add link", systemImage: "link") }
                        Button { showingNewCategory = true } label: { Label("New category", systemImage: "folder.badge.plus") }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add")
                }
            }
            .sheet(isPresented: $showingNewCategory) {
                CategoryEditor(title: "New \(platform.name) category") { name, icon, color in
                    store.addCategory(name: name, icon: icon, color: color, platform: platform)
                }
            }
            .sheet(item: $editingCategory) { category in
                CategoryEditor(title: "Edit category", category: category) { name, icon, color in
                    var changed = category
                    changed.name = name
                    changed.icon = icon
                    changed.color = color
                    store.updateCategory(changed)
                }
            }
            .deleteCategoryDialog($deletingCategory)
            .sheet(isPresented: $showingAddLink) { AddLinkView(defaultPlatform: platform) }
            .sheet(isPresented: $showingSignIn, onDismiss: {
                Task { await store.fillMissingMetadata(cookies: await session.instagramCookies()) }
            }) { InstagramSignInView() }
        }
    }

    private var categoryGrid: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(store.categories(for: platform)) { category in
                NavigationLink(value: CategoryRoute(id: category.id, platform: platform)) {
                    CategoryCard(categoryID: category.id, platform: platform)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button { editingCategory = category } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { deletingCategory = category } label: { Label("Delete", systemImage: "trash") }
                }
            }
            if store.count(in: nil, platform: platform) > 0 {
                NavigationLink(value: CategoryRoute(id: nil, platform: platform)) {
                    CategoryCard(categoryID: nil, platform: platform)
                }
                .buttonStyle(.plain)
            }
            Button { showingNewCategory = true } label: {
                VStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 26, weight: .semibold))
                    Text("New category").font(.subheadline.weight(.medium))
                }
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity)
                .frame(height: CategoryCard.height)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                )
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let query = search.lowercased()
        let matches = store.library.reels
            .filter { $0.platform == platform }
            .filter {
                $0.note.lowercased().contains(query)
                    || ($0.title ?? "").lowercased().contains(query)
                    || $0.url.absoluteString.lowercased().contains(query)
            }
            .sorted { $0.dateAdded > $1.dateAdded }
        if matches.isEmpty {
            Text("No reels match “\(search)”").foregroundStyle(.secondary).padding(.top, 20)
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(matches) { reel in
                    ReelRow(reel: reel, showCategory: true)
                    Divider()
                }
            }
        }
    }
}

struct CategoryRoute: Hashable {
    let id: UUID?
    let platform: Platform
}

/// A category as a card: a peek at its latest reels on top, icon and name below.
struct CategoryCard: View {
    @EnvironmentObject private var store: ReelStore
    let categoryID: UUID?
    let platform: Platform

    static let peekHeight: CGFloat = 150
    static let height: CGFloat = peekHeight + 58

    var body: some View {
        let style = store.style(for: categoryID)
        let reels = store.reels(in: categoryID, platform: platform)
        VStack(spacing: 0) {
            peek(reels: Array(reels.prefix(3)), style: style)
                .frame(height: Self.peekHeight)
                .frame(maxWidth: .infinity)
                .clipped()

            HStack(spacing: 10) {
                CategoryBadge(icon: style.icon, color: style.color, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(style.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(reels.count == 1 ? "1 reel" : "\(reels.count) reels")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 58)
        }
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(style.name), \(reels.count) reels")
        .accessibilityAddTraits(.isButton)
    }

    /// One big thumbnail plus two small ones, or the category icon when it's empty.
    @ViewBuilder
    private func peek(reels: [SavedReel], style: (name: String, icon: String, color: Color)) -> some View {
        switch reels.count {
        case 0:
            ZStack {
                style.color.opacity(0.18)
                Image(systemName: style.icon)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(style.color.opacity(0.7))
            }
        case 1:
            PeekTile(reel: reels[0])
        default:
            HStack(spacing: 2) {
                PeekTile(reel: reels[0])
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
                VStack(spacing: 2) {
                    PeekTile(reel: reels[1])
                    if reels.count > 2 { PeekTile(reel: reels[2]) }
                }
                .frame(width: 58)
            }
        }
    }
}

private struct PeekTile: View {
    let reel: SavedReel
    var body: some View {
        Color(.tertiarySystemBackground)
            .overlay { ReelThumbnail(reel: reel) }
            .clipped()
    }
}

private struct HowToCard: View {
    let platform: Platform
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save your first \(platform.name) video").font(.headline)
            Label("Open a video in \(platform.name)", systemImage: "1.circle")
            Label("Tap Share, then More…, then Arkiver", systemImage: "2.circle")
            Label("Pick a category. Done!", systemImage: "3.circle")
            Text("Tip: in the share sheet, tap More… → Edit to pin Arkiver to the front.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

extension View {
    /// "Delete <category>?" confirmation; its reels move to Unsorted.
    func deleteCategoryDialog(_ category: Binding<ReelCategory?>, onDeleted: @escaping () -> Void = {}) -> some View {
        modifier(DeleteCategoryDialog(category: category, onDeleted: onDeleted))
    }
}

private struct DeleteCategoryDialog: ViewModifier {
    @EnvironmentObject private var store: ReelStore
    @Binding var category: ReelCategory?
    let onDeleted: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete \(category?.name ?? "category")?",
            isPresented: Binding(get: { category != nil }, set: { if !$0 { category = nil } }),
            titleVisibility: .visible,
            presenting: category
        ) { target in
            Button("Delete category", role: .destructive) {
                store.deleteCategory(target)
                onDeleted()
            }
        } message: { target in
            let count = store.count(in: target.id)
            Text(count == 0 ? "This category is empty." : "Its \(count) reel\(count == 1 ? "" : "s") will move to Unsorted.")
        }
    }
}
