import Foundation

/// The edits of one recording. The video file itself is never changed.
struct EditProject: Codable {
    /// 1: cuts. 2: audio tracks. 3: picture layers. 4: video layers.
    static let currentVersion = 4

    var version = EditProject.currentVersion
    var id = UUID()
    var videoName: String
    /// Keeps access to the video between launches, even if it is moved or renamed.
    var videoBookmark: Data
    var edits = Edits()

    private enum CodingKeys: String, CodingKey {
        case version, id, videoName, videoBookmark, cuts, tracks, layers, videoVolume, isVideoMuted
    }

    init(videoName: String, videoBookmark: Data) {
        self.videoName = videoName
        self.videoBookmark = videoBookmark
    }

    /// Projects saved by older versions have no fields for audio and layers.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let savedVersion = try values.decode(Int.self, forKey: .version)
        guard savedVersion <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: values,
                debugDescription: "Saved by a newer version of the app."
            )
        }
        id = try values.decode(UUID.self, forKey: .id)
        videoName = try values.decode(String.self, forKey: .videoName)
        videoBookmark = try values.decode(Data.self, forKey: .videoBookmark)
        edits.cuts = try values.decode(CutList.self, forKey: .cuts)
        edits.tracks = try values.decodeIfPresent([AudioTrack].self, forKey: .tracks) ?? []
        edits.layers = try values.decodeIfPresent([Layer].self, forKey: .layers) ?? []
        edits.videoVolume = try values.decodeIfPresent(Double.self, forKey: .videoVolume) ?? 1
        edits.isVideoMuted = try values.decodeIfPresent(Bool.self, forKey: .isVideoMuted) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(id, forKey: .id)
        try values.encode(videoName, forKey: .videoName)
        try values.encode(videoBookmark, forKey: .videoBookmark)
        try values.encode(edits.cuts, forKey: .cuts)
        try values.encode(edits.tracks, forKey: .tracks)
        try values.encode(edits.layers, forKey: .layers)
        try values.encode(edits.videoVolume, forKey: .videoVolume)
        try values.encode(edits.isVideoMuted, forKey: .isVideoMuted)
    }
}

/// Stores projects as JSON files, and voice recordings, inside the app's own container.
enum ProjectStore {
    static func find(for video: URL) -> EditProject? {
        guard let folder = try? folder("Projects"),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: folder,
                  includingPropertiesForKeys: nil
              )
        else { return nil }
        let wanted = path(of: video)
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let project = try? JSONDecoder().decode(EditProject.self, from: data),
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
        let file = try folder("Projects").appendingPathComponent("\(project.id.uuidString).json")
        try encoder.encode(project).write(to: file, options: .atomic)
    }

    /// Read access is enough, and it also works for files on read-only disks.
    static func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    static func resolve(_ bookmark: Data) -> URL? {
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    static func voiceFile(_ name: String, project: UUID) throws -> URL {
        try folder("Voice/\(project.uuidString)").appendingPathComponent(name)
    }

    /// Voice recordings that were deleted in the editor go to the Trash, not away for good.
    static func trashUnusedVoice(of project: EditProject) {
        guard let folder = try? folder("Voice/\(project.id.uuidString)"),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: folder,
                  includingPropertiesForKeys: nil
              )
        else { return }
        let used = Set(project.edits.tracks.compactMap { track -> String? in
            if case .voice(let name) = track.source { return name }
            return nil
        })
        for file in files where !used.contains(file.lastPathComponent) {
            try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
    }

    private static func path(of url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func folder(_ name: String) throws -> URL {
        let folder = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
