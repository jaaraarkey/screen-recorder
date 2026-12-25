import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// The open recording, its cuts and the preview player.
/// All positions are in seconds of the original recording.
@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var project: EditProject?
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    @Published private var undone: [CutList] = []
    @Published private var history: [CutList] = []
    @Published var selection: TimeSpan?
    @Published var selectedCut: TimeSpan?

    let player = AVPlayer()

    private var asset: AVURLAsset?
    private var openedURLs: [URL] = []
    private var rebuildTask: Task<Void, Never>?
    private var pendingSeek: Double?
    private var isSeeking = false
    private var isRebuilding = false
    private var playAfterSeek = false
    private var timeObserver: Any?
    private var statusObserver: AnyCancellable?

    static let frame = 1.0 / 30

    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !undone.isEmpty }
    var cuts: CutList { project?.cuts ?? CutList() }
    var editedDuration: Double { cuts.keptLength(duration: duration) }
    var editedPosition: Double { cuts.editedTime(fromSource: position) }

    init() {
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.playerMoved(to: time.seconds) }
        }
        statusObserver = player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                MainActor.assumeIsolated { self?.playerChanged(status) }
            }
    }

    // MARK: - Opening

    func chooseRecording() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        panel.allowsMultipleSelection = false
        panel.directoryURL = RecordingFolder.load()
        panel.message = "Choose a recording to edit"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await open(url) }
    }

    /// `folder` is needed when the app reaches the file through the save folder, not the open panel.
    func open(_ url: URL, in folder: URL? = nil) async {
        guard !isLoading else { return }
        close()
        isLoading = true
        defer { isLoading = false }
        do {
            for item in [folder, url].compactMap({ $0 }) where item.startAccessingSecurityScopedResource() {
                openedURLs.append(item)
            }
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let (length, tracks) = try await asset.load(.duration, .tracks)
            guard tracks.contains(where: { $0.mediaType == .video }), length.seconds > 0 else {
                throw RecorderError.notAVideo
            }
            let bookmark = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            var project = ProjectStore.find(for: url)
                ?? EditProject(videoName: url.lastPathComponent, videoBookmark: bookmark)
            project.videoName = url.lastPathComponent
            project.videoBookmark = bookmark

            self.asset = asset
            duration = length.seconds
            self.project = project
            position = visible(0)
            rebuild()
        } catch {
            close()
            message = error.localizedDescription
        }
    }

    func close() {
        rebuildTask?.cancel()
        rebuildTask = nil
        isRebuilding = false
        pendingSeek = nil
        pause()
        player.replaceCurrentItem(with: nil)
        history = []
        undone = []
        project = nil
        asset = nil
        duration = 0
        position = 0
        selection = nil
        selectedCut = nil
        message = nil
        openedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        openedURLs = []
    }

    // MARK: - Playback

    func togglePlay() {
        guard project != nil else { return }
        if player.timeControlStatus != .paused || playAfterSeek {
            pause()
            return
        }
        if editedPosition >= editedDuration - Self.frame { seek(to: 0) }
        // Playing before a seek ends would stop at once when the player is still at the end.
        if isSeeking || isRebuilding {
            playAfterSeek = true
        } else {
            player.play()
        }
    }

    func pause() {
        playAfterSeek = false
        player.pause()
    }

    func step(_ seconds: Double) {
        pause()
        let edited = min(max(0, editedPosition + seconds), editedDuration)
        seek(to: cuts.sourceTime(fromEdited: edited, duration: duration))
    }

    func seek(to time: Double) {
        guard project != nil else { return }
        position = visible(min(max(0, time), duration))
        pendingSeek = position
        guard !isSeeking, !isRebuilding else { return }
        isSeeking = true
        // While the mouse moves, only the newest position matters.
        Task {
            while let target = pendingSeek, !isRebuilding {
                pendingSeek = nil
                let edited = min(cuts.editedTime(fromSource: target), editedDuration - Self.frame)
                await player.seek(
                    to: EditedVideo.time(max(0, edited)),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
            }
            isSeeking = false
            if playAfterSeek, !isRebuilding {
                playAfterSeek = false
                player.play()
            }
        }
    }

    private func playerMoved(to edited: Double) {
        guard isPlaying, !isSeeking, !isRebuilding, project != nil else { return }
        position = cuts.sourceTime(fromEdited: edited, duration: duration)
    }

    private func playerChanged(_ status: AVPlayer.TimeControlStatus) {
        isPlaying = status != .paused
        let atEnd = player.currentTime().seconds >= editedDuration - Self.frame / 2
        if !isPlaying, atEnd, !isSeeking, !isRebuilding, project != nil {
            position = cuts.kept(duration: duration).last?.end ?? 0
        }
    }

    /// Removed pieces are not in the preview, so a position inside one moves to its edge.
    private func visible(_ time: Double) -> Double {
        guard let cut = cuts.cut(at: time) else { return time }
        return cut.end < duration ? cut.end : cut.start
    }

    // MARK: - Editing

    /// False when the video already starts or ends at the playhead.
    var canSetStart: Bool { editedPosition > Self.frame / 2 }
    var canSetEnd: Bool { editedPosition < editedDuration - Self.frame / 2 }

    /// The edited video starts at the playhead: everything before it is cut.
    func setStart() {
        guard canSetStart else { return }
        remove(TimeSpan(start: 0, end: position), thenSeekTo: position)
    }

    /// The edited video ends at the playhead: everything after it is cut.
    func setEnd() {
        guard canSetEnd else { return }
        remove(TimeSpan(start: position, end: duration), thenSeekTo: position)
    }

    func clearSelection() {
        selection = nil
        selectedCut = nil
    }

    func cutSelection() {
        guard let selection else { return }
        remove(selection, thenSeekTo: selection.start)
    }

    private func remove(_ span: TimeSpan, thenSeekTo time: Double) {
        var new = cuts
        new.add(span, duration: duration)
        guard new.keptLength(duration: duration) >= 0.5 else {
            message = "At least half a second of the recording has to stay."
            return
        }
        clearSelection()
        change(to: new)
        seek(to: time)
    }

    func restoreSelectedCut() {
        guard let cut = selectedCut else { return }
        var new = cuts
        new.restore(cut)
        clearSelection()
        change(to: new)
        seek(to: cut.start)
    }

    func undo() {
        guard let previous = history.popLast() else { return }
        undone.append(cuts)
        clearSelection()
        apply(previous)
    }

    func redo() {
        guard let next = undone.popLast() else { return }
        history.append(cuts)
        clearSelection()
        apply(next)
    }

    private func change(to new: CutList) {
        guard new != cuts else { return }
        history.append(cuts)
        undone = []
        apply(new)
    }

    private func apply(_ new: CutList) {
        project?.cuts = new
        position = visible(position)
        message = nil
        save()
        rebuild()
    }

    private func save() {
        guard let project else { return }
        do {
            try ProjectStore.save(project)
        } catch {
            message = "The edits could not be saved: \(error.localizedDescription)"
        }
    }

    private func rebuild() {
        guard let asset else { return }
        rebuildTask?.cancel()
        pause()
        isRebuilding = true
        let pieces = cuts.kept(duration: duration)
        rebuildTask = Task {
            do {
                let video = try await EditedVideo.build(from: asset, keeping: pieces)
                guard !Task.isCancelled else { return }
                player.replaceCurrentItem(with: AVPlayerItem(asset: video))
                isRebuilding = false
                seek(to: position)
            } catch {
                guard !Task.isCancelled else { return }
                isRebuilding = false
                message = "The preview could not be built: \(error.localizedDescription)"
            }
        }
    }
}
