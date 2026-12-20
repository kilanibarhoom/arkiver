import SwiftUI

/// One category's reels as a grid of thumbnails, like Instagram's Saved tab.
/// YouTube videos are listed as full-width rows instead, and open in YouTube when tapped.
struct CategoryReelsView: View {
    @EnvironmentObject private var store: ReelStore
    @EnvironmentObject private var session: InstagramSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let categoryID: UUID?
    let platform: Platform
    @State private var playing: SavedReel?
    @State private var editingReel: SavedReel?
    @State private var editingCategory: ReelCategory?
    @State private var deletingCategory: ReelCategory?
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @State private var confirmingDelete = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)

    var body: some View {
        let reels = store.reels(in: categoryID, platform: platform)
        let style = store.style(for: categoryID)
        ScrollView {
            if reels.isEmpty {
                ContentUnavailableView(
                    "Nothing here yet",
                    systemImage: "film.stack",
                    description: Text("Share a video from \(platform.name) and pick this category.")
                )
                .padding(.top, 80)
            }
            if platform == .youtube {
                LazyVStack(spacing: 0) {
                    ForEach(reels) { reel in
                        Button { tap(reel) } label: {
                            HStack(spacing: 0) {
                                if selecting {
                                    SelectionMark(isOn: selected.contains(reel.id)).padding(.leading, 8)
                                }
                                YouTubeRow(reel: reel)
                            }
                            .opacity(selecting && !selected.contains(reel.id) ? 0.75 : 1)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { ReelActions(reel: reel, onEdit: { editingReel = reel }) }
                        Divider().padding(.leading, 16)
                    }
                }
                .padding(.bottom, 100)
            } else {
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(reels) { reel in
                        Button { tap(reel) } label: {
                            ReelTile(reel: reel)
                                .overlay(alignment: .topLeading) {
                                    if selecting { SelectionMark(isOn: selected.contains(reel.id)) }
                                }
                                .opacity(selecting && !selected.contains(reel.id) ? 0.75 : 1)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { ReelActions(reel: reel, onEdit: { editingReel = reel }) }
                    }
                }
                .padding(.bottom, 100)
            }
        }
        .refreshable { await refresh() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    CategoryBadge(icon: style.icon, color: style.color, size: 24)
                    Text(style.name).font(.headline)
                    PlatformLogo(platform: platform, size: 16)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if !reels.isEmpty {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selected.removeAll()
                    }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if selecting { selectionBar } else { floatingMenu }
        }
        .task(id: categoryID) {
            // Warm the whole category (top first, three at a time), so reels start right away when tapped.
            VideoResolver.shared.prefetch(reels, signedIn: session.isSignedIn)
        }
        .fullScreenCover(item: $playing) { start in
            ReelsFeedView(reelIDs: reels.map(\.id), startID: start.id)
                .environmentObject(store)
                .environmentObject(session)
        }
        .sheet(item: $editingReel) { EditReelView(reel: $0) }
        .sheet(item: $editingCategory) { category in
            CategoryEditor(title: "Edit category", category: category) { name, icon, color in
                var changed = category
                changed.name = name
                changed.icon = icon
                changed.color = color
                store.updateCategory(changed)
            }
        }
        .deleteCategoryDialog($deletingCategory, onDeleted: { dismiss() })
        .confirmationDialog(
            "Delete \(selected.count) reel\(selected.count == 1 ? "" : "s")?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                for reel in reels where selected.contains(reel.id) { store.delete(reel) }
                selected.removeAll()
                selecting = false
            }
        } message: {
            Text("They'll be removed from this app. Nothing changes on \(platform.name).")
        }
    }

    /// Pull to refresh: pick up newly shared reels, re-fetch thumbnails and captions,
    /// and forget remembered video lookups so stuck reels are tried again.
    private func refresh() async {
        store.reload()
        let reels = store.reels(in: categoryID, platform: platform)
        VideoResolver.shared.refresh(reels)
        await session.refresh()
        let cookies = await session.instagramCookies()
        await store.refreshMetadata(for: reels, cookies: cookies)
        VideoResolver.shared.prefetch(reels, signedIn: session.isSignedIn)
        Diagnostics.log("pull to refresh · \(reels.count) reels · signedIn=\(session.isSignedIn)")
    }

    private func tap(_ reel: SavedReel) {
        guard selecting else {
            // YouTube videos aren't played here: they open in the YouTube app (or the website).
            if reel.platform == .youtube { openURL(reel.url) } else { playing = reel }
            return
        }
        if selected.contains(reel.id) { selected.remove(reel.id) } else { selected.insert(reel.id) }
    }

    /// Bottom-right button with the category's actions.
    private var floatingMenu: some View {
        Menu {
            if let category = store.category(id: categoryID) {
                Button { editingCategory = category } label: { Label("Edit name, icon & color", systemImage: "pencil") }
            }
            if !store.reels(in: categoryID, platform: platform).isEmpty {
                Button { selecting = true } label: { Label("Select reels to remove", systemImage: "checkmark.circle") }
            }
            if let category = store.category(id: categoryID) {
                Divider()
                Button(role: .destructive) { deletingCategory = category } label: { Label("Delete category", systemImage: "trash") }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(store.style(for: categoryID).color.gradient, in: Circle())
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
        }
        .accessibilityLabel("Category options")
        .padding(20)
    }

    /// Shown while selecting: move or delete the chosen reels.
    private var selectionBar: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(store.categories(for: platform)) { category in
                    Button {
                        for reel in store.reels(in: categoryID, platform: platform) where selected.contains(reel.id) {
                            store.move(reel, to: category.id)
                        }
                        selected.removeAll()
                        selecting = false
                    } label: {
                        Label(category.name, systemImage: category.icon)
                    }
                    .disabled(category.id == categoryID)
                }
            } label: {
                Label("Move", systemImage: "folder")
                    .font(.headline)
                    .padding(.horizontal, 18).frame(height: 50)
                    .background(.regularMaterial, in: Capsule())
            }
            Button { confirmingDelete = true } label: {
                Label(selected.isEmpty ? "Delete" : "Delete \(selected.count)", systemImage: "trash")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 50)
                    .background(Color.red.gradient, in: Capsule())
            }
        }
        .disabled(selected.isEmpty)
        .opacity(selected.isEmpty ? 0.5 : 1)
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
        .padding(20)
    }
}

private struct SelectionMark: View {
    let isOn: Bool
    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, isOn ? Color.accentColor : .black.opacity(0.3))
            .shadow(radius: 2)
            .padding(6)
            .accessibilityLabel(isOn ? "Selected" : "Not selected")
    }
}

private struct ReelTile: View {
    let reel: SavedReel

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(9 / 16, contentMode: .fit)
            .overlay { ReelThumbnail(reel: reel) }
            .overlay(alignment: .bottomLeading) {
                Text(reel.displayTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "play.fill")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(6)
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(reel.displayTitle)
            .accessibilityAddTraits(.isButton)
    }
}

/// The saved thumbnail, or a placeholder until it's been fetched.
struct ReelThumbnail: View {
    @EnvironmentObject private var store: ReelStore
    let reel: SavedReel

    var body: some View {
        // Reading thumbnailVersion makes this redraw when a new thumbnail arrives.
        let _ = store.thumbnailVersion
        let current = store.library.reels.first { $0.id == reel.id } ?? reel
        if let file = store.thumbnailFile(for: current), let image = UIImage(contentsOfFile: file.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            // No thumbnail (yet): X never gives one, Facebook often doesn't.
            PlatformLogo(platform: current.platform, size: 30, color: .secondary)
        }
    }
}

/// Long-press menu for a reel.
struct ReelActions: View {
    @EnvironmentObject private var store: ReelStore
    @Environment(\.openURL) private var openURL
    let reel: SavedReel
    var onEdit: () -> Void

    var body: some View {
        Button(action: onEdit) { Label("Edit note", systemImage: "pencil") }
        Menu {
            ForEach(store.categories(for: reel.platform)) { category in
                Button { store.move(reel, to: category.id) } label: { Label(category.name, systemImage: category.icon) }
                    .disabled(category.id == reel.categoryID)
            }
        } label: {
            Label("Move to…", systemImage: "folder")
        }
        Button { openURL(reel.url) } label: { Label("Open in \(reel.platform.name) app", systemImage: "arrow.up.forward.app") }
        Button { UIPasteboard.general.url = reel.url } label: { Label("Copy link", systemImage: "doc.on.doc") }
        Button(role: .destructive) { store.delete(reel) } label: { Label("Delete", systemImage: "trash") }
    }
}

/// A reel in a list (used for search results).
struct ReelRow: View {
    @EnvironmentObject private var store: ReelStore
    @EnvironmentObject private var session: InstagramSession
    @Environment(\.openURL) private var openURL
    let reel: SavedReel
    let showCategory: Bool
    @State private var playing = false
    @State private var editing = false

    var body: some View {
        Button { if reel.platform == .youtube { openURL(reel.url) } else { playing = true } } label: {
            HStack(spacing: 12) {
                Color(.secondarySystemBackground)
                    .frame(width: 48, height: 64)
                    .overlay { ReelThumbnail(reel: reel) }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(reel.displayTitle)
                        .font(.body)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if showCategory {
                            CategoryLabel(categoryID: reel.categoryID).labelStyle(.titleAndIcon)
                        }
                        Text(reel.dateAdded, format: .dateTime.day().month(.abbreviated))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { ReelActions(reel: reel, onEdit: { editing = true }) }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { store.delete(reel) } label: { Label("Delete", systemImage: "trash") }
            Button { editing = true } label: { Label("Edit", systemImage: "pencil") }.tint(.blue)
        }
        .fullScreenCover(isPresented: $playing) {
            ReelsFeedView(reelIDs: [reel.id], startID: reel.id)
                .environmentObject(store)
                .environmentObject(session)
        }
        .sheet(isPresented: $editing) { EditReelView(reel: reel) }
    }
}

struct EditReelView: View {
    @EnvironmentObject private var store: ReelStore
    @Environment(\.dismiss) private var dismiss
    @State var reel: SavedReel

    var body: some View {
        NavigationStack {
            Form {
                Section("Note") {
                    TextField("What's this reel about?", text: $reel.note, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section("Category") {
                    Picker("Category", selection: $reel.categoryID) {
                        Label("Unsorted", systemImage: CategoryStyle.unsorted.icon).tag(UUID?.none)
                        ForEach(store.categories(for: reel.platform)) { category in
                            Label(category.name, systemImage: category.icon).tag(UUID?.some(category.id))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section {
                    if let title = reel.title { Text(title).font(.footnote) }
                    Text(reel.url.absoluteString).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .navigationTitle("Edit reel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.update(reel)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// A saved YouTube video as one full-width row: thumbnail, title, channel and a hint that it opens in YouTube.
struct YouTubeRow: View {
    @EnvironmentObject private var store: ReelStore
    let reel: SavedReel

    var body: some View {
        let current = store.library.reels.first { $0.id == reel.id } ?? reel
        HStack(alignment: .top, spacing: 12) {
            Color(.secondarySystemBackground)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(width: 150)
                .overlay { ReelThumbnail(reel: current) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(current.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                if let author = current.author {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Label("Opens in YouTube", systemImage: "arrow.up.forward.app")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens in YouTube")
        .accessibilityAddTraits(.isButton)
    }
}
