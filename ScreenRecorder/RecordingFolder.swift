import AppKit
import Foundation

/// Remembers the folder the user picked and checks its free space.
@MainActor
enum RecordingFolder {
    private static let bookmarkKey = "recordingFolderBookmark"

    static var hasSavedFolder: Bool {
        UserDefaults.standard.data(forKey: bookmarkKey) != nil
    }

    /// Returns nil if nothing was picked yet or the drive is not connected.
    static func load() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }

        if isStale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            try? save(url)
        }
        return url
    }

    static func choose() throws -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Here"
        panel.message = "Choose where recordings are saved"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard FileManager.default.isWritableFile(atPath: url.path) else {
            throw RecorderError.folderNotWritable
        }
        try save(url)
        return url
    }

    static func freeBytes(at url: URL) -> Int64? {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: url.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    private static func save(_ url: URL) throws {
        let data = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(data, forKey: bookmarkKey)
    }
}
