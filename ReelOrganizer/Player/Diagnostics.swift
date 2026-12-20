import Foundation

/// A small local log of how reels load, kept in the app's Documents folder (never sent anywhere).
/// Used to investigate reels that won't play: each lookup step, what Instagram returned, and player failures.
enum Diagnostics {
    private static let queue = DispatchQueue(label: "diagnostics")
    private static let maxBytes = 600_000

    private static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var logURL: URL { folder.appendingPathComponent("diagnostics.log") }

    static func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            let url = logURL
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attributes[.size] as? Int, size > maxBytes {
                // Keep the newest half.
                if let data = try? Data(contentsOf: url) {
                    try? data.suffix(maxBytes / 2).write(to: url)
                }
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    /// A copy of the saved reels list, so loading problems can be replayed with the same reels.
    static func snapshotLibrary(from file: URL) {
        queue.async {
            let target = folder.appendingPathComponent("library-snapshot.json")
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.copyItem(at: file, to: target)
        }
    }
}
