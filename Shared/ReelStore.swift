import Foundation
import Combine

/// Keeps the library in one JSON file inside the App Group container,
/// so the main app and the share extension read and write the same data.
final class ReelStore: ObservableObject {
    @Published private(set) var library: Library
    /// false when the App Group isn't available (e.g. signing without the capability):
    /// the app still works, but reels saved from the share sheet won't show up in it.
    let isShared: Bool
    /// Bumped whenever a thumbnail is written, so image views reload.
    @Published private(set) var thumbnailVersion = 0

    let fileURL: URL
    private let thumbnailsDir: URL
    private var metadataAttempted = Set<UUID>()

    init() {
        let groupID = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String ?? ""
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            fileURL = container.appendingPathComponent("library.json")
            isShared = true
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            fileURL = docs.appendingPathComponent("library.json")
            isShared = false
        }
        thumbnailsDir = fileURL.deletingLastPathComponent().appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbnailsDir, withIntermediateDirectories: true)
        library = Self.read(from: fileURL) ?? .starter
        let cleaned = cleanUpLinks()
        let merged = removeDuplicates()
        let separated = separateCategoriesByApp()
        if cleaned || merged || separated { persist() }
    }

    /// Rewrites saved links into their clean form (/reel/CODE/ on Instagram) (older versions kept them as shared).
    /// Returns true if anything changed.
    @discardableResult
    private func cleanUpLinks() -> Bool {
        var changed = false
        for index in library.reels.indices {
            let clean = ReelLink.normalized(library.reels[index].url)
            if clean != library.reels[index].url {
                library.reels[index].url = clean
                changed = true
            }
        }
        return changed
    }

    // MARK: Thumbnails and captions

    func thumbnailFile(for reel: SavedReel) -> URL? {
        guard reel.hasThumbnail == true else { return nil }
        return thumbnailsDir.appendingPathComponent("\(reel.id.uuidString).jpg")
    }

    /// Stores the caption and thumbnail fetched for a reel.
    func apply(_ metadata: ReelMetadata, to reelID: UUID) {
        reload()
        guard let index = library.reels.firstIndex(where: { $0.id == reelID }) else { return }
        if let title = metadata.title { library.reels[index].title = title }
        if let author = metadata.author { library.reels[index].author = author }
        if let canonical = metadata.canonicalURL { library.reels[index].url = canonical }
        if let jpeg = metadata.thumbnailJPEG {
            let file = thumbnailsDir.appendingPathComponent("\(reelID.uuidString).jpg")
            if (try? jpeg.write(to: file, options: .atomic)) != nil {
                library.reels[index].hasThumbnail = true
            }
        }
        mergeDuplicate(of: reelID)
        persist()
        thumbnailVersion += 1
    }

    /// A /share/ link only reveals which post it is once resolved. If that post was already saved,
    /// keep the older entry (with its thumbnail), take the newer category choice and note, and drop the copy.
    private func mergeDuplicate(of reelID: UUID) {
        guard let newIndex = library.reels.firstIndex(where: { $0.id == reelID }) else { return }
        let key = ReelLink.identity(of: library.reels[newIndex].url)
        guard let oldIndex = library.reels.firstIndex(where: { $0.id != reelID && ReelLink.identity(of: $0.url) == key })
        else { return }
        let newer = library.reels[newIndex]
        library.reels[oldIndex].categoryID = newer.categoryID
        if !newer.note.isEmpty { library.reels[oldIndex].note = newer.note }
        if library.reels[oldIndex].title == nil { library.reels[oldIndex].title = newer.title }
        if library.reels[oldIndex].hasThumbnail != true, newer.hasThumbnail == true {
            // Keep the copy's thumbnail by moving its file over.
            let from = thumbnailsDir.appendingPathComponent("\(newer.id.uuidString).jpg")
            let to = thumbnailsDir.appendingPathComponent("\(library.reels[oldIndex].id.uuidString).jpg")
            try? FileManager.default.removeItem(at: to)
            try? FileManager.default.moveItem(at: from, to: to)
            library.reels[oldIndex].hasThumbnail = true
        } else if newer.hasThumbnail == true {
            try? FileManager.default.removeItem(at: thumbnailsDir.appendingPathComponent("\(newer.id.uuidString).jpg"))
        }
        library.reels.remove(at: newIndex)
    }

    /// Merges any reels that turn out to be the same post (e.g. saved by an older version, or two short
    /// links that resolved to one post), keeping the oldest entry. Returns true if anything changed.
    @discardableResult
    private func removeDuplicates() -> Bool {
        var changed = false
        var seen = Set<String>()
        // Newest last, so each newer copy is folded into the older one already seen.
        for reel in library.reels.sorted(by: { $0.dateAdded < $1.dateAdded }) {
            let key = ReelLink.identity(of: reel.url)
            if seen.contains(key) {
                mergeDuplicate(of: reel.id)
                changed = true
            } else {
                seen.insert(key)
            }
        }
        return changed
    }

    /// Keeps every reel in a category of its own app. Categories used to be shared by all apps
    /// (and start out as Instagram's), so a TikTok video in "Funny" gets a TikTok "Funny" with the
    /// same name, icon and color, created once per app and reused. Returns true if anything changed.
    @discardableResult
    private func separateCategoriesByApp() -> Bool {
        var changed = false
        for index in library.reels.indices {
            let reel = library.reels[index]
            guard let categoryID = reel.categoryID,
                  let category = library.categories.first(where: { $0.id == categoryID }),
                  category.platform != reel.platform else { continue }
            let copy: ReelCategory
            if let existing = library.categories.first(where: { $0.platform == reel.platform && $0.name == category.name }) {
                copy = existing
            } else {
                copy = ReelCategory(name: category.name, icon: category.icon, color: category.color, platform: reel.platform)
                library.categories.append(copy)
            }
            library.reels[index].categoryID = copy.id
            changed = true
        }
        return changed
    }

    /// Re-fetches captions and thumbnails for these reels, even ones that already have them
    /// (pull to refresh). Four at a time.
    @MainActor
    func refreshMetadata(for reels: [SavedReel], cookies: [HTTPCookie]) async {
        var pending = reels[...]
        while !pending.isEmpty {
            let batch = Array(pending.prefix(4))
            pending = pending.dropFirst(4)
            let results = await withTaskGroup(of: (UUID, ReelMetadata?).self) { group in
                for reel in batch {
                    group.addTask { (reel.id, await ReelMetadataFetcher.fetch(reel.url, cookies: cookies)) }
                }
                var collected: [(UUID, ReelMetadata?)] = []
                for await result in group { collected.append(result) }
                return collected
            }
            for (id, metadata) in results {
                if let metadata { apply(metadata, to: id) }
            }
        }
    }

    /// Fetches captions and thumbnails for reels that don't have them yet (once per launch per reel).
    @MainActor
    func fillMissingMetadata(cookies: [HTTPCookie]) async {
        let missing = library.reels.filter { reel in
            let fileMissing = thumbnailFile(for: reel).map { !FileManager.default.fileExists(atPath: $0.path) } ?? true
            return fileMissing && !metadataAttempted.contains(reel.id)
        }
        for reel in missing {
            metadataAttempted.insert(reel.id)
            if let metadata = await ReelMetadataFetcher.fetch(reel.url, cookies: cookies) {
                apply(metadata, to: reel.id)
            }
        }
    }

    // MARK: Reading

    var categories: [ReelCategory] { library.categories }

    /// One app's categories, in their saved order.
    func categories(for platform: Platform) -> [ReelCategory] {
        library.categories.filter { $0.platform == platform }
    }

    /// A category's reels, newest first; only one app's when platform is given.
    func reels(in categoryID: UUID?, platform: Platform? = nil) -> [SavedReel] {
        library.reels
            .filter { $0.categoryID == categoryID && (platform == nil || $0.platform == platform) }
            .sorted { $0.dateAdded > $1.dateAdded }
    }

    func count(in categoryID: UUID?, platform: Platform? = nil) -> Int {
        library.reels.filter { $0.categoryID == categoryID && (platform == nil || $0.platform == platform) }.count
    }

    func category(id: UUID?) -> ReelCategory? {
        library.categories.first { $0.id == id }
    }

    /// The saved reel for this post, matching any link shape (and the resolved address of a short link, if known).
    func existingReel(for url: URL, resolved: URL? = nil) -> SavedReel? {
        let keys = Set([url, resolved].compactMap { $0 }.map { ReelLink.identity(of: $0) })
        return library.reels.first { keys.contains(ReelLink.identity(of: $0.url)) }
    }

    /// Picks up changes the share extension made while the app was in the background.
    func reload() {
        if let fresh = Self.read(from: fileURL) {
            library = fresh
            let cleaned = cleanUpLinks()
            let merged = removeDuplicates()
            let separated = separateCategoriesByApp()
            if cleaned || merged || separated { persist() }
        }
    }

    // MARK: Reels

    /// What saving did. A post is only ever stored once per app: saving it again never adds a copy.
    enum SaveOutcome: Equatable {
        /// A new reel.
        case added
        /// Already saved in this category: nothing changed (a new note is still kept).
        case alreadyInCategory
        /// Already saved in another category: moved here instead of copied.
        case moved(from: UUID?)
    }

    /// Saves a reel, or, if the post is already saved under any link shape, keeps the one copy
    /// and moves it to the chosen category. `resolved` is a short link's real address, when known.
    @discardableResult
    func save(url: URL, resolved: URL? = nil, categoryID: UUID?, note: String = "") -> (reel: SavedReel, outcome: SaveOutcome) {
        reload()
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a category of this link's own app; anything else saves to Unsorted.
        let linkPlatform = Platform(url: resolved ?? url) ?? .instagram
        let categoryID = category(id: categoryID)?.platform == linkPlatform ? categoryID : nil
        if let existing = existingReel(for: url, resolved: resolved),
           let index = library.reels.firstIndex(where: { $0.id == existing.id }) {
            let previous = library.reels[index].categoryID
            library.reels[index].categoryID = categoryID
            if !trimmedNote.isEmpty { library.reels[index].note = trimmedNote }
            if let resolved, !ReelLink.hasPostID(library.reels[index].url) { library.reels[index].url = ReelLink.normalized(resolved) }
            persist()
            return (library.reels[index], previous == categoryID ? .alreadyInCategory : .moved(from: previous))
        }
        let reel = SavedReel(url: ReelLink.normalized(resolved ?? url), note: trimmedNote, categoryID: categoryID)
        library.reels.append(reel)
        persist()
        return (reel, .added)
    }

    /// A short sentence for the save confirmation.
    func message(for outcome: SaveOutcome, categoryID: UUID?, platform: Platform) -> String {
        let name = category(id: categoryID)?.name ?? "Unsorted"
        switch outcome {
        case .added: return "Saved to \(name) in \(platform.name)"
        case .alreadyInCategory: return "Duplicate: already saved in \(name)"
        case .moved(let from): return "Duplicate: moved from \(category(id: from)?.name ?? "Unsorted") to \(name)"
        }
    }

    func update(_ reel: SavedReel) {
        guard let index = library.reels.firstIndex(where: { $0.id == reel.id }) else { return }
        library.reels[index] = reel
        persist()
    }

    func move(_ reel: SavedReel, to categoryID: UUID?) {
        var changed = reel
        changed.categoryID = categoryID
        update(changed)
    }

    func delete(_ reel: SavedReel) {
        if let file = thumbnailFile(for: reel) { try? FileManager.default.removeItem(at: file) }
        library.reels.removeAll { $0.id == reel.id }
        persist()
    }

    // MARK: Categories

    @discardableResult
    func addCategory(name: String, icon: String, color: String, platform: Platform) -> ReelCategory {
        reload()
        let category = ReelCategory(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            color: color,
            platform: platform
        )
        library.categories.append(category)
        persist()
        return category
    }

    func updateCategory(_ category: ReelCategory) {
        guard let index = library.categories.firstIndex(where: { $0.id == category.id }) else { return }
        library.categories[index] = category
        persist()
    }

    /// Deletes the category; its reels move to Unsorted rather than being lost.
    func deleteCategory(_ category: ReelCategory) {
        library.categories.removeAll { $0.id == category.id }
        for index in library.reels.indices where library.reels[index].categoryID == category.id {
            library.reels[index].categoryID = nil
        }
        persist()
    }

    func moveCategories(from source: IndexSet, to destination: Int) {
        library.categories.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    // MARK: File

    private func persist() {
        guard let data = try? JSONEncoder().encode(library) else { return }
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinationError) { url in
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func read(from url: URL) -> Library? {
        var result: Library?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            guard let data = try? Data(contentsOf: url) else { return }
            result = try? JSONDecoder().decode(Library.self, from: data)
        }
        return result
    }
}
