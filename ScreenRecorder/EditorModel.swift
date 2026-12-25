import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// The open recording, its cuts, added sound and layers, and the preview player.
/// All positions are in seconds of the original recording.
@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var project: EditProject?
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    @Published private(set) var voice: VoiceState = .idle
    @Published private(set) var voiceLevel: Float = 0
    @Published private(set) var export: ExportState?
    @Published private(set) var missingTracks: Set<UUID> = []
    @Published private(set) var missingLayers: Set<UUID> = []
    /// Pixels of the video, zero until the preview is ready.
    @Published private(set) var videoSize = CGSize.zero
    @Published private var undone: [Edits] = []
    @Published private var history: [Edits] = []
    @Published var selection: TimeSpan?
    @Published var selectedCut: TimeSpan?
    @Published var selectedTrack: UUID?
    @Published var selectedLayer: UUID?

    enum VoiceState {
        case idle
        case starting
        case recording
        case finishing
    }

    enum ExportState: Equatable {
        case running(Double)
        case done(URL, size: Int64)
        case failed(String)
    }

    let player = AVPlayer()

    private var asset: AVURLAsset?
    private var video: EditedVideo?
    private var trackAssets: [UUID: AVURLAsset] = [:]
    private var contents: [UUID: EditedVideo.Overlay.Content] = [:]
    private var exportTask: Task<Void, Never>?
    private var editsBeforeDrag: Edits?
    private var recorder: VoiceRecorder?
    private var voiceFileName = ""
    private var playedFrom = 0.0
    private var firstPlayed: VoiceTiming.Mark?
    private var lastPlayed: VoiceTiming.Mark?
    private var openedURLs: [URL] = []
    private var rebuildTask: Task<Void, Never>?
    private var pendingSeek: Double?
    private var isSeeking = false
    private var isRebuilding = false
    private var playAfterSeek = false
    private var timeObserver: Any?
    private var statusObserver: AnyCancellable?

    static let frame = 1.0 / 30
    static let mostTracks = 8
    static let mostLayers = 8

    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !undone.isEmpty }
    var edits: Edits { project?.edits ?? Edits() }
    var cuts: CutList { edits.cuts }
    var tracks: [AudioTrack] { edits.tracks }
    var layers: [Layer] { edits.layers }
    var canAddLayer: Bool { project != nil && voice == .idle && layers.count < Self.mostLayers }
    /// Layers shown at the playhead, the front one last.
    var visibleLayers: [Layer] {
        let now = editedPosition
        return layers.filter { layer in
            let start = editedStart(of: layer)
            return now >= start - 0.001 && now < start + layer.length - 0.001 && contents[layer.id] != nil
        }
    }
    var canAddTrack: Bool { project != nil && voice == .idle && tracks.count < Self.mostTracks }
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
            guard let (length, tracks) = try? await asset.load(.duration, .tracks) else {
                throw RecorderError.damagedVideo
            }
            guard tracks.contains(where: { $0.mediaType == .video }), length.seconds > 0 else {
                throw RecorderError.notAVideo
            }
            let bookmark = try ProjectStore.bookmark(for: url)
            var project = ProjectStore.find(for: url)
                ?? EditProject(videoName: url.lastPathComponent, videoBookmark: bookmark)
            project.videoName = url.lastPathComponent
            project.videoBookmark = bookmark
            for track in project.edits.tracks { await openFile(of: track, in: project.id) }
            for layer in project.edits.layers { await openContent(of: layer) }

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
        guard voice == .idle else { return }
        endDrag()
        if let project { ProjectStore.trashUnusedVoice(of: project) }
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
        video = nil
        trackAssets = [:]
        missingTracks = []
        contents = [:]
        missingLayers = []
        videoSize = .zero
        selectedTrack = nil
        selectedLayer = nil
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
        guard voice == .idle else {
            Task { await stopVoice() }
            return
        }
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
        guard voice == .idle else { return }
        pause()
        let edited = min(max(0, editedPosition + seconds), editedDuration)
        seek(to: cuts.sourceTime(fromEdited: edited, duration: duration))
    }

    func seek(to time: Double) {
        guard project != nil, voice == .idle else { return }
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
        // At the very end the player has no position any more, so the last known one stays.
        if voice == .recording, let mark = playerMark() { lastPlayed = mark }
    }

    private func playerChanged(_ status: AVPlayer.TimeControlStatus) {
        isPlaying = status != .paused
        let atEnd = player.currentTime().seconds >= editedDuration - Self.frame / 2
        if !isPlaying, atEnd, !isSeeking, !isRebuilding, project != nil {
            position = cuts.kept(duration: duration).last?.end ?? 0
        }
        if !isPlaying, voice == .recording { Task { await stopVoice() } }
    }

    /// Removed pieces are not in the preview, so a position inside one moves to its edge.
    private func visible(_ time: Double) -> Double {
        guard let cut = cuts.cut(at: time) else { return time }
        return cut.end < duration ? cut.end : cut.start
    }

    // MARK: - Editing

    /// False when the video already starts or ends at the playhead.
    var canSetStart: Bool { voice == .idle && editedPosition > Self.frame / 2 }
    var canSetEnd: Bool { voice == .idle && editedPosition < editedDuration - Self.frame / 2 }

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
        selectedTrack = nil
        selectedLayer = nil
    }

    func cutSelection() {
        guard voice == .idle, let selection else { return }
        remove(selection, thenSeekTo: selection.start)
    }

    private func remove(_ span: TimeSpan, thenSeekTo time: Double) {
        var new = edits
        new.cuts.add(span, duration: duration)
        guard new.cuts.keptLength(duration: duration) >= 0.5 else {
            message = "At least half a second of the recording has to stay."
            return
        }
        clearSelection()
        change(to: new)
        seek(to: time)
    }

    func restoreSelectedCut() {
        guard voice == .idle, let cut = selectedCut else { return }
        var new = edits
        new.cuts.restore(cut)
        clearSelection()
        change(to: new)
        seek(to: cut.start)
    }

    func undo() {
        guard voice == .idle, export == nil, let previous = history.popLast() else { return }
        undone.append(edits)
        clearSelection()
        apply(previous)
    }

    func redo() {
        guard voice == .idle, export == nil, let next = undone.popLast() else { return }
        history.append(edits)
        clearSelection()
        apply(next)
    }

    private func change(to new: Edits) {
        guard new != edits else { return }
        history.append(edits)
        undone = []
        apply(new)
    }

    private func apply(_ new: Edits) {
        let needsRebuild = Self.composed(new) != Self.composed(edits)
        project?.edits = new
        position = visible(position)
        message = nil
        save()
        if needsRebuild {
            rebuild()
        } else {
            updateVolumes()
            updateLayers()
        }
    }

    /// The part that needs a new composition. Volumes, pictures, places and sizes do not, so playback goes on.
    private static func composed(_ edits: Edits) -> Edits {
        var plain = edits
        plain.videoVolume = 1
        plain.isVideoMuted = false
        plain.layers = plain.layers.filter { $0.clip != nil }
            .map { layer in
                var layer = layer
                layer.place(center: .zero, width: 1)
                layer.clip?.volume = 1
                layer.clip?.isMuted = false
                return layer
            }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        for index in plain.tracks.indices {
            plain.tracks[index].volume = 1
            plain.tracks[index].isMuted = false
        }
        return plain
    }

    // MARK: - Added sound

    func chooseSounds() {
        guard canAddTrack else { return }
        pause()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        panel.message = "Choose audio files to add at the playhead"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await addSounds(urls) }
    }

    func addSounds(_ urls: [URL]) async {
        guard canAddTrack, let id = project?.id else { return }
        var new = edits
        var problem: String?
        for url in urls {
            guard new.tracks.count < Self.mostTracks else {
                problem = "A video can have up to \(Self.mostTracks) added tracks."
                break
            }
            do {
                let track = AudioTrack(
                    name: url.deletingPathExtension().lastPathComponent,
                    source: .file(bookmark: try ProjectStore.bookmark(for: url)),
                    start: position,
                    length: 0
                )
                guard let asset = await openFile(of: track, in: id),
                      try await !asset.loadTracks(withMediaType: .audio).isEmpty
                else { throw RecorderError.noSound(url.lastPathComponent) }
                var ready = track
                ready.length = try await asset.load(.duration).seconds
                new.tracks.append(ready)
            } catch {
                problem = error.localizedDescription
            }
        }
        // The project could have been closed while the files were loading.
        guard project?.id == id else { return }
        change(to: new)
        if let last = new.tracks.last, problem == nil { selectedTrack = last.id }
        if let problem { message = problem }
    }

    /// Opens the file behind a track. A missing file keeps its track, only without sound.
    @discardableResult
    private func openFile(of track: AudioTrack, in project: UUID) async -> AVURLAsset? {
        var url: URL?
        switch track.source {
        case .voice(let name):
            url = try? ProjectStore.voiceFile(name, project: project)
        case .file(let bookmark):
            url = ProjectStore.resolve(bookmark)
            if let url, url.startAccessingSecurityScopedResource() { openedURLs.append(url) }
        }
        guard let url, FileManager.default.isReadableFile(atPath: url.path) else {
            missingTracks.insert(track.id)
            return nil
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        trackAssets[track.id] = asset
        return asset
    }

    func deleteTrack(_ id: UUID) {
        guard voice == .idle else { return }
        var new = edits
        new.tracks.removeAll { $0.id == id }
        if selectedTrack == id { selectedTrack = nil }
        change(to: new)
    }

    func toggleMute(_ id: UUID?) {
        guard voice == .idle else { return }
        var new = edits
        if let index = new.tracks.firstIndex(where: { $0.id == id }) {
            new.tracks[index].isMuted.toggle()
        } else if let index = new.layers.firstIndex(where: { $0.id == id }) {
            new.layers[index].clip?.isMuted.toggle()
        } else if id == nil {
            new.isVideoMuted.toggle()
        }
        change(to: new)
    }

    /// Start of a track in seconds of the edited video.
    func editedStart(of track: AudioTrack) -> Double {
        cuts.editedTime(fromSource: track.start)
    }

    func moveTrack(_ id: UUID, toEdited time: Double) {
        guard voice == .idle else { return }
        var new = edits
        guard let index = new.tracks.firstIndex(where: { $0.id == id }) else { return }
        let edited = min(max(0, time), max(0, editedDuration - Self.frame))
        new.tracks[index].start = cuts.sourceTime(fromEdited: edited, duration: duration)
        change(to: new)
    }

    // MARK: - Layers

    func chooseLayers() {
        guard canAddLayer else { return }
        pause()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .quickTimeMovie, .mpeg4Movie]
        panel.allowsMultipleSelection = true
        panel.message = "Choose pictures or videos to show at the playhead"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await addLayers(urls) }
    }

    func addLayers(_ urls: [URL]) async {
        guard canAddLayer, videoSize.width > 0, let id = project?.id else { return }
        var added: [Layer] = []
        var problem: String?
        for url in urls {
            guard layers.count + added.count < Self.mostLayers else {
                problem = "A video can have up to \(Self.mostLayers) pictures and videos."
                break
            }
            do {
                var layer = Layer(
                    name: url.deletingPathExtension().lastPathComponent,
                    bookmark: try ProjectStore.bookmark(for: url),
                    start: position,
                    length: 5,
                    width: 1,
                    aspect: 1
                )
                guard let content = await openContent(of: layer) else {
                    missingLayers.remove(layer.id)
                    throw RecorderError.notALayer(url.lastPathComponent)
                }
                let size: CGSize
                switch content {
                case .picture(let image):
                    size = CGSize(width: image.width, height: image.height)
                case .video(let asset):
                    let details = try await Self.details(of: asset)
                    size = details.size
                    layer.clip = details.clip
                    layer.length = details.clip.fileLength
                }
                layer.width = Layer.startingWidth(of: size, in: videoSize)
                layer.aspect = size.width / size.height
                added.append(layer)
            } catch {
                problem = error.localizedDescription
            }
        }
        // The project could have been closed or changed while the files were loading.
        guard project?.id == id, voice == .idle, export == nil else { return }
        var new = edits
        new.layers += added
        change(to: new)
        if let last = added.last { select(layer: last.id) }
        if let problem { message = problem }
    }

    private static func details(of asset: AVAsset) async throws -> (size: CGSize, clip: Layer.Clip) {
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecorderError.notAVideo
        }
        let (transform, naturalSize, range) = try await video.load(.preferredTransform, .naturalSize, .timeRange)
        let hasSound = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        return (
            EditedVideo.upright(transform, naturalSize).1,
            Layer.Clip(fileLength: range.end.seconds, hasSound: hasSound)
        )
    }

    /// Opens the file behind a layer. A missing file keeps its layer, only without a picture.
    @discardableResult
    private func openContent(of layer: Layer) async -> EditedVideo.Overlay.Content? {
        var content: EditedVideo.Overlay.Content?
        if let url = ProjectStore.resolve(layer.bookmark) {
            let hasAccess = url.startAccessingSecurityScopedResource()
            if let image = await Task.detached(operation: { PictureFile.load(url) }).value {
                content = .picture(image)
            } else {
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                if let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty {
                    content = .video(asset)
                }
            }
            // Pictures are in memory now, but a video is read while it plays.
            if hasAccess, case .video = content {
                openedURLs.append(url)
            } else if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let content { contents[layer.id] = content } else { missingLayers.insert(layer.id) }
        return content
    }

    func select(layer id: UUID) {
        clearSelection()
        selectedLayer = id
    }

    func deleteLayer(_ id: UUID) {
        guard voice == .idle else { return }
        var new = edits
        new.layers.removeAll { $0.id == id }
        if selectedLayer == id { selectedLayer = nil }
        change(to: new)
    }

    /// Moves a picture one step towards the front, or back.
    func reorderLayer(_ id: UUID, toFront: Bool) {
        guard canReorder(id, toFront: toFront), let index = layers.firstIndex(where: { $0.id == id }) else { return }
        var new = edits
        new.layers.swapAt(index, index + (toFront ? 1 : -1))
        change(to: new)
    }

    func canReorder(_ id: UUID, toFront: Bool) -> Bool {
        voice == .idle && layers.count > 1 && (toFront ? layers.last : layers.first)?.id != id
    }

    /// Start of a layer in seconds of the edited video.
    func editedStart(of layer: Layer) -> Double {
        cuts.editedTime(fromSource: layer.start)
    }

    func setLayer(_ id: UUID, start: Double? = nil, length: Double? = nil, skip: Double? = nil) {
        guard voice == .idle, let index = layers.firstIndex(where: { $0.id == id }) else { return }
        var new = edits
        if let start {
            let edited = min(max(0, start), max(0, editedDuration - Self.frame))
            new.layers[index].start = cuts.sourceTime(fromEdited: edited, duration: duration)
        }
        if let length { new.layers[index].trim(length: length) }
        if let skip { new.layers[index].trim(skip: skip) }
        change(to: new)
    }

    func dragLayer(_ id: UUID, center: CGPoint, width: Double? = nil) {
        guard beginDrag(), let index = layers.firstIndex(where: { $0.id == id }) else { return }
        project?.edits.layers[index].place(center: center, width: width ?? layers[index].width)
        updateLayers()
    }

    func dragLayer(_ id: UUID, toSource time: Double) {
        guard beginDrag(), let index = layers.firstIndex(where: { $0.id == id }) else { return }
        project?.edits.layers[index].start = visible(min(max(0, time), duration - Self.frame))
        updateLayers()
    }

    /// Moves one end of a layer on the timeline while the other one stays. This trims a video.
    func dragLayer(_ id: UUID, end isEnd: Bool, toSource time: Double) {
        guard beginDrag(), let index = layers.firstIndex(where: { $0.id == id }) else { return }
        let start = editedStart(of: layers[index])
        let target = cuts.editedTime(fromSource: visible(min(max(0, time), duration)))
        if isEnd {
            project?.edits.layers[index].trim(length: target - start)
        } else {
            let end = start + layers[index].length
            // A video cannot begin before its file does.
            let earliest = layers[index].clip.map { start - $0.skip } ?? 0
            let edited = min(max(target, earliest), end - Layer.shortest)
            project?.edits.layers[index].start = cuts.sourceTime(fromEdited: edited, duration: duration)
            project?.edits.layers[index].length = end - edited
            if let skip = layers[index].clip?.skip {
                project?.edits.layers[index].clip?.skip = max(0, skip + edited - start)
            }
        }
        updateLayers()
    }

    private var overlays: [EditedVideo.Overlay] {
        layers.compactMap { layer in
            contents[layer.id].map {
                EditedVideo.Overlay(layer: layer, content: $0, start: editedStart(of: layer))
            }
        }
    }

    private func updateLayers() {
        player.currentItem?.videoComposition = video?.drawing(overlays)
    }

    // MARK: - Dragging

    // Sliders and dragged tracks change many times per second. Only the whole move is saved and undone.

    func dragVolume(_ id: UUID?, to volume: Double) {
        guard beginDrag() else { return }
        if let id {
            if let index = tracks.firstIndex(where: { $0.id == id }) {
                project?.edits.tracks[index].volume = volume
            } else if let index = layers.firstIndex(where: { $0.id == id }) {
                project?.edits.layers[index].clip?.volume = volume
            }
        } else {
            project?.edits.videoVolume = volume
        }
        updateVolumes()
    }

    func dragTrack(_ id: UUID, toSource time: Double) {
        guard beginDrag(), let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        project?.edits.tracks[index].start = visible(min(max(0, time), duration - Self.frame))
    }

    private func beginDrag() -> Bool {
        guard project != nil, voice == .idle else { return false }
        if editsBeforeDrag == nil { editsBeforeDrag = edits }
        return true
    }

    func endDrag() {
        guard let before = editsBeforeDrag else { return }
        editsBeforeDrag = nil
        let after = edits
        project?.edits = before
        change(to: after)
    }

    private func updateVolumes() {
        player.currentItem?.audioMix = video?.mix(for: edits)
    }

    // MARK: - Export

    var isExporting: Bool {
        if case .running = export { return true }
        return false
    }

    func chooseExport() {
        guard let project, voice == .idle, export == nil else { return }
        pause()
        endDrag()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        let name = (project.videoName as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(name) edited.mp4"
        panel.message = "Save the edited video as MP4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startExport(to: url)
    }

    func startExport(to url: URL) {
        guard project != nil, voice == .idle, export == nil else { return }
        pause()
        export = .running(0)
        exportTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Exporting the video"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                let size = try await writeVideo(to: url)
                export = .done(url, size: size)
            } catch {
                // Errors caused by cancelling are not worth showing.
                let isDriveGone = RecordingFolder.freeBytes(at: url.deletingLastPathComponent()) == nil
                let text = isDriveGone
                    ? "The drive or folder is no longer available. Reconnect it or choose another place."
                    : error.localizedDescription
                export = Task.isCancelled ? nil : .failed(text)
            }
            exportTask = nil
        }
    }

    /// Writes next to the destination first, so a cancelled export never leaves a broken file
    /// and never damages an older one with the same name.
    private func writeVideo(to url: URL) async throws -> Int64 {
        guard let asset else { throw RecorderError.notAVideo }
        let used = [asset.url] + trackAssets.values.map(\.url) + layerFiles
        if used.contains(where: { Self.isSameFile($0, url) }) { throw RecorderError.exportOverSource }
        if let missing = tracks.first(where: { missingTracks.contains($0.id) }) {
            throw RecorderError.missingSound(missing.name)
        }
        if let missing = layers.first(where: { missingLayers.contains($0.id) }) {
            throw RecorderError.missingLayer(missing.name)
        }
        let video = try await EditedVideo.build(
            from: asset,
            keeping: cuts.kept(duration: duration),
            adding: sounds,
            overlays: overlays
        )
        let size = try await video.composition.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? .zero
        let needed = VideoExporter.largestFile(size: size, seconds: editedDuration)
        if let free = RecordingFolder.freeBytes(at: url.deletingLastPathComponent()), free < needed {
            throw RecorderError.noSpaceToExport(needed)
        }
        let files = FileManager.default
        // Some drives do not offer a place for drafts. The app's own temporary folder works for all of them.
        let folder = (try? files.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: url,
            create: true
        )) ?? files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let draft = folder.appendingPathComponent("export.mp4")
        let exporter = try await VideoExporter(
            composition: video.composition,
            mix: video.mix(for: edits),
            drawing: video.drawing(overlays),
            to: draft
        ) { progress in
            Task { @MainActor [weak self] in
                if self?.isExporting == true { self?.export = .running(progress) }
            }
        }
        try await exporter.run()
        try Task.checkCancellation()
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: draft)
        } else {
            try files.moveItem(at: draft, to: url)
        }
        let written = try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        return written?.int64Value ?? 0
    }

    private var layerFiles: [URL] {
        contents.values.compactMap { content in
            if case .video(let asset) = content { return (asset as? AVURLAsset)?.url }
            return nil
        }
    }

    private static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        func id(_ url: URL) -> NSObjectProtocol? {
            var url = url
            url.removeAllCachedResourceValues()
            return try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        }
        if let first = id(first), let second = id(second) { return first.isEqual(second) }
        return first.standardizedFileURL == second.standardizedFileURL
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    func closeExport() {
        guard !isExporting else { return }
        export = nil
    }

    func showExportedFile() {
        guard case .done(let url, _) = export else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        closeExport()
    }

    // MARK: - Voice

    /// Plays the video from the playhead and records the microphone along with it.
    func startVoice(microphone: String?) async {
        guard canAddTrack, let id = project?.id else { return }
        message = nil
        pause()
        if editedPosition >= editedDuration - 0.5 { seek(to: 0) }
        voice = .starting
        voiceLevel = 0
        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecorderError.microphoneDenied }
            voiceFileName = "\(UUID().uuidString).m4a"
            let recorder = VoiceRecorder(
                url: try ProjectStore.voiceFile(voiceFileName, project: id),
                onLevel: { level in Task { @MainActor [weak self] in self?.voiceLevel = level } },
                onEnded: { Task { @MainActor [weak self] in await self?.stopVoice() } }
            )
            try await recorder.start(microphone: microphone)
            self.recorder = recorder
            try await playForVoice()
            voice = .recording
        } catch {
            pause()
            if let recorder { _ = try? await recorder.stop() }
            recorder = nil
            voice = .idle
            message = error.localizedDescription
        }
    }

    private func playForVoice() async throws {
        while isSeeking || isRebuilding { try await Task.sleep(for: .milliseconds(20)) }
        playedFrom = player.currentTime().seconds
        firstPlayed = nil
        lastPlayed = nil
        player.play()
        for _ in 0..<250 {
            try await Task.sleep(for: .milliseconds(20))
            if player.timeControlStatus == .playing, let mark = playerMark(), mark.position > playedFrom + 0.05 {
                firstPlayed = mark
                lastPlayed = mark
                return
            }
        }
        throw RecorderError.cannotPlay
    }

    /// Where the player is at this moment of the Mac's clock.
    private func playerMark() -> VoiceTiming.Mark? {
        guard let timebase = player.currentItem?.timebase, CMTimebaseGetRate(timebase) > 0 else { return nil }
        let clock = CMClockGetHostTimeClock()
        let now = CMClockGetTime(clock)
        return VoiceTiming.Mark(
            host: now.seconds,
            position: CMSyncConvertTime(now, from: clock, to: timebase).seconds
        )
    }

    func stopVoice() async {
        guard voice == .recording, let recorder else { return }
        voice = .finishing
        if let mark = playerMark() { lastPlayed = mark }
        pause()
        do {
            let result = try await recorder.stop()
            await addVoice(result)
        } catch {
            message = error.localizedDescription
        }
        voice = .idle
        self.recorder = nil
        voiceLevel = 0
    }

    private func addVoice(_ result: VoiceRecorder.Result) async {
        guard let id = project?.id, let firstPlayed, let lastPlayed, let timing = VoiceTiming(
            playedFrom: playedFrom,
            player: (firstPlayed, lastPlayed),
            file: (result.first, result.last)
        ) else {
            message = RecorderError.noMicrophone.localizedDescription
            return
        }
        let number = tracks.filter(\.isVoice).count + 1
        let track = AudioTrack(
            name: "Voice \(number)",
            source: .voice(fileName: voiceFileName),
            start: cuts.sourceTime(fromEdited: timing.start, duration: duration),
            skip: timing.skip,
            length: timing.length,
            stretch: timing.stretch
        )
        await openFile(of: track, in: id)
        var new = edits
        new.tracks.append(track)
        change(to: new)
        voice = .idle
        selectedTrack = track.id
        seek(to: track.start)
        if result.peak < 0.001 {
            message = "The voice recording is silent. Check the microphone and its volume."
        }
    }

    /// Saves a running voice recording before the app quits.
    func finishBeforeQuit() async {
        while voice != .idle {
            if voice == .recording { await stopVoice() }
            try? await Task.sleep(for: .milliseconds(100))
        }
        cancelExport()
        await exportTask?.value
        endDrag()
    }

    private func save() {
        guard let project else { return }
        do {
            try ProjectStore.save(project)
        } catch {
            message = "The edits could not be saved: \(error.localizedDescription)"
        }
    }

    /// Added tracks with their files. Missing files are left out.
    private var sounds: [EditedVideo.Sound] {
        tracks.compactMap { track in
            trackAssets[track.id].map {
                EditedVideo.Sound(track: track, asset: $0, start: editedStart(of: track))
            }
        }
    }

    private func rebuild() {
        guard let asset else { return }
        rebuildTask?.cancel()
        pause()
        isRebuilding = true
        let pieces = cuts.kept(duration: duration)
        let sounds = sounds
        let overlays = overlays
        rebuildTask = Task {
            do {
                let video = try await EditedVideo.build(
                    from: asset,
                    keeping: pieces,
                    adding: sounds,
                    overlays: overlays
                )
                guard !Task.isCancelled else { return }
                self.video = video
                videoSize = video.size
                let item = AVPlayerItem(asset: video.composition)
                item.audioTimePitchAlgorithm = .varispeed
                item.audioMix = video.mix(for: edits)
                item.videoComposition = video.drawing(overlays)
                player.replaceCurrentItem(with: item)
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
