import Foundation

/// The edits of one recording. The video file itself is never changed.
struct EditProject: Codable {
    static let currentVersion = 1

    var version = EditProject.currentVersion
    var id = UUID()
    var videoName: String
    /// Keeps access to the video between launches, even if it is moved or renamed.
    var videoBookmark: Data
    var cuts = CutList()
}

/// Stores projects as JSON files inside the app's own container.
enum ProjectStore {
    static func find(for video: URL) -> EditProject? {
        guard let folder = try? folder(),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: folder,
                  includingPropertiesForKeys: nil
              )
        else { return nil }
        let wanted = path(of: video)
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let project = try? JSONDecoder().decode(EditProject.self, from: data),
                  project.version <= EditProject.currentVersion,
                  let saved = resolve(project.videoBookmark),
                  path(of: saved) == wanted
            else { continue }
            return project
        }
        return nil
    }

    static func save(_ project: EditProject) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = try folder().appendingPathComponent("\(project.id.uuidString).json")
        try encoder.encode(project).write(to: file, options: .atomic)
    }

    private static func resolve(_ bookmark: Data) -> URL? {
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    private static func path(of url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func folder() throws -> URL {
        let folder = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
