import AppKit
import AVFoundation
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
    private var safetyWatch: Task<Void, Never>?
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
            watch(folder, windowID: source.windowID)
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
        safetyWatch?.cancel()
        safetyWatch = nil
        do {
            try await engine.stop()
            lastFile = currentFile
        } catch {
            message = await explain(error)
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

    /// The file is written in parts, so most of it survives even when writing fails.
    private func explain(_ error: Error) async -> String {
        guard let currentFile, let folder = accessedFolder ?? folder else { return error.localizedDescription }
        guard FileManager.default.fileExists(atPath: folder.path) else {
            return "Recording stopped because the drive was disconnected. Reconnect it: everything except the last few seconds should be there."
        }
        let length = try? await AVURLAsset(url: currentFile).load(.duration)
        guard let length, length.seconds > 0 else { return error.localizedDescription }
        lastFile = currentFile
        return "\(error.localizedDescription). Everything except the last few seconds was saved."
    }

    /// Stops while the file can still be closed properly, and when there is nothing left to record.
    private func watch(_ folder: URL, windowID: CGWindowID?) {
        safetyWatch = Task { [weak self] in
            var seconds = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                seconds += 1
                var reason: String?
                if seconds % 5 == 0 {
                    self.freeBytes = RecordingFolder.freeBytes(at: folder)
                    if let free = self.freeBytes, free < Self.minimumToContinue {
                        reason = "the drive is almost full"
                    }
                }
                // macOS does not report a closed window, the picture would just freeze.
                if let windowID, !CaptureSource.windowExists(windowID) {
                    reason = "the window was closed"
                }
                if let reason {
                    self.message = "Recording stopped because \(reason)."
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
