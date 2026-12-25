import AppKit
import Combine
import Foundation

/// Connects the window to the capture engine and guards the recording.
@MainActor
final class RecorderModel: ObservableObject {
    enum Phase {
        case idle
        case starting
        case recording
        case finishing
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var sources: [CaptureSource] = []
    @Published var selectedID: String?
    @Published private(set) var folder: URL?
    @Published private(set) var freeBytes: Int64?
    @Published private(set) var startedAt: Date?
    @Published private(set) var lastFile: URL?
    @Published private(set) var message: String?

    private var engine: CaptureEngine?
    private var currentFile: URL?
    private var accessedFolder: URL?
    private var diskWatch: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var endedWhileStarting = false

    private static let minimumToStart: Int64 = 2_000_000_000
    private static let minimumToContinue: Int64 = 1_000_000_000

    var folderText: String {
        if let folder { return folder.path }
        return RecordingFolder.hasSavedFolder ? "Drive not connected" : "Not chosen yet"
    }

    var canStart: Bool {
        phase == .idle && selectedID != nil && folder != nil
    }

    // MARK: - Setup

    func refresh() async {
        guard phase == .idle else { return }
        updateFolder()
        do {
            let found = try await CaptureSource.loadAll()
            guard phase == .idle else { return }
            sources = found
            if !found.contains(where: { $0.id == selectedID }) {
                selectedID = found.first?.id
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func chooseFolder() {
        do {
            guard try RecordingFolder.choose() != nil else { return }
            message = nil
            updateFolder()
        } catch {
            message = error.localizedDescription
        }
    }

    func showLastFile() {
        guard let lastFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastFile])
    }

    // MARK: - Recording

    func start() async {
        guard phase == .idle else { return }
        phase = .starting
        message = nil
        lastFile = nil
        endedWhileStarting = false
        do {
            guard let source = sources.first(where: { $0.id == selectedID }) else {
                throw RecorderError.noSource
            }
            let folder = try openFolder()
            let file = folder.appendingPathComponent(Self.newFileName())
            let engine = try CaptureEngine(filter: source.makeFilter(), url: file) { [weak self] text in
                Task { @MainActor in await self?.captureEnded(text) }
            }
            try await engine.start()
            self.engine = engine
            currentFile = file
            startedAt = Date()
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled],
                reason: "Recording the screen"
            )
            phase = .recording
            watchDisk(folder)
            if endedWhileStarting { await stop() }
        } catch {
            closeFolder()
            message = error.localizedDescription
            phase = .idle
        }
    }

    func stop() async {
        guard phase == .recording, let engine else { return }
        phase = .finishing
        diskWatch?.cancel()
        diskWatch = nil
        do {
            try await engine.stop()
            lastFile = currentFile
        } catch {
            message = error.localizedDescription
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        self.engine = nil
        currentFile = nil
        startedAt = nil
        closeFolder()
        phase = .idle
        updateFolder()
    }

    func finishBeforeQuit() async {
        while phase != .idle {
            if phase == .recording {
                await stop()
            } else {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    // MARK: - Safety

    private func captureEnded(_ text: String?) async {
        if let text { message = "Recording stopped: \(text)" }
        if phase == .starting {
            endedWhileStarting = true
        } else {
            await stop()
        }
    }

    private func watchDisk(_ folder: URL) {
        diskWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                self.freeBytes = RecordingFolder.freeBytes(at: folder)
                if let free = self.freeBytes, free < Self.minimumToContinue {
                    self.message = "Recording stopped because the drive is almost full."
                    // A separate task, because stop() cancels this one.
                    Task { await self.stop() }
                    return
                }
            }
        }
    }

    private func openFolder() throws -> URL {
        guard let folder = RecordingFolder.load() else { throw RecorderError.folderUnavailable }
        if folder.startAccessingSecurityScopedResource() { accessedFolder = folder }
        guard FileManager.default.fileExists(atPath: folder.path) else {
            throw RecorderError.folderUnavailable
        }
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            throw RecorderError.folderNotWritable
        }
        if let free = RecordingFolder.freeBytes(at: folder), free < Self.minimumToStart {
            throw RecorderError.lowDiskSpace
        }
        return folder
    }

    private func closeFolder() {
        accessedFolder?.stopAccessingSecurityScopedResource()
        accessedFolder = nil
    }

    private func updateFolder() {
        folder = RecordingFolder.load()
        guard let folder else {
            freeBytes = nil
            return
        }
        let hasAccess = folder.startAccessingSecurityScopedResource()
        freeBytes = RecordingFolder.freeBytes(at: folder)
        if hasAccess { folder.stopAccessingSecurityScopedResource() }
    }

    private static func newFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Screen Recording \(formatter.string(from: Date())).mov"
    }
}
