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
        if cleanUpLinks() { persist() }
    }

    /// Rewrites saved links into the clean /reel/CODE/ form (older versions kept them as shared).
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
        guard let newIndex = library.reels.firstIndex(where: { $0.id == reelID }),
              ReelLink.shortcode(in: library.reels[newIndex].url) != nil else { return }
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

    func reels(in categoryID: UUID?) -> [SavedReel] {
        library.reels
            .filter { $0.categoryID == categoryID }
            .sorted { $0.dateAdded > $1.dateAdded }
    }

    func count(in categoryID: UUID?) -> Int {
        library.reels.filter { $0.categoryID == categoryID }.count
    }

    func category(id: UUID?) -> ReelCategory? {
        library.categories.first { $0.id == id }
    }

    func existingReel(for url: URL) -> SavedReel? {
        let key = ReelLink.identity(of: url)
        return library.reels.first { ReelLink.identity(of: $0.url) == key }
    }

    /// Picks up changes the share extension made while the app was in the background.
    func reload() {
        if let fresh = Self.read(from: fileURL) {
            library = fresh
            if cleanUpLinks() { persist() }
        }
    }

    // MARK: Reels

    /// Saves a reel, or moves it if the same link is already saved. Returns the stored reel.
    @discardableResult
    func save(url: URL, categoryID: UUID?, note: String = "") -> SavedReel {
        reload()
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = existingReel(for: url),
           let index = library.reels.firstIndex(where: { $0.id == existing.id }) {
            library.reels[index].categoryID = categoryID
            if !trimmedNote.isEmpty { library.reels[index].note = trimmedNote }
            persist()
            return library.reels[index]
        }
        let reel = SavedReel(url: ReelLink.normalized(url), note: trimmedNote, categoryID: categoryID)
        library.reels.append(reel)
        persist()
        return reel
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
    func addCategory(name: String, icon: String, color: String) -> ReelCategory {
        reload()
        let category = ReelCategory(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            color: color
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
