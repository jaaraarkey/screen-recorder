import AppKit
import AVKit
import SwiftUI

struct EditorView: View {
    @EnvironmentObject private var editor: EditorModel
    @State private var range = TimelineRange()
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 12) {
            header
            PlayerView(player: editor.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            playback
            TimelineView(range: $range)
                .frame(height: 70)
            tools
            if let message = editor.message {
                Text(message).foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 560)
        .onAppear {
            range = TimelineRange(start: 0, length: max(editor.duration, 0.1))
            startKeys()
        }
        .onChange(of: editor.position) { _, position in follow(position) }
        .onDisappear { stopKeys() }
    }

    // MARK: - Parts

    private var header: some View {
        HStack {
            Button("Back", systemImage: "chevron.left") { editor.close() }
            Spacer()
            Text(editor.project?.videoName ?? "")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { editor.undo() }
                .disabled(!editor.canUndo)
                .help("Undo (Cmd+Z)")
            Button("Redo", systemImage: "arrow.uturn.forward") { editor.redo() }
                .disabled(!editor.canRedo)
                .help("Redo (Shift+Cmd+Z)")
        }
    }

    private var playback: some View {
        HStack(spacing: 12) {
            Button("Previous Frame", systemImage: "backward.frame") { editor.step(-EditorModel.frame) }
                .help("Previous frame (Left Arrow, with Shift: 1 second)")
            Button(
                editor.isPlaying ? "Pause" : "Play",
                systemImage: editor.isPlaying ? "pause.fill" : "play.fill"
            ) { editor.togglePlay() }
                .help("Play or pause (Space)")
            Button("Next Frame", systemImage: "forward.frame") { editor.step(EditorModel.frame) }
                .help("Next frame (Right Arrow, with Shift: 1 second)")
            Text("\(TimeText.long(editor.editedPosition)) / \(TimeText.long(editor.editedDuration))")
                .monospacedDigit()
                .help("Position and length of the edited video")
            Spacer()
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
            Slider(value: zoom, in: 0...1) { Text("Zoom") }
                .labelsHidden()
                .frame(width: 140)
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
        }
        .labelStyle(.iconOnly)
    }

    private var tools: some View {
        HStack(spacing: 12) {
            Button("Set Start") { editor.setStart() }
                .disabled(!editor.canSetStart)
                .help("Start the video at the playhead and cut everything before it (I)")
            Button("Set End") { editor.setEnd() }
                .disabled(!editor.canSetEnd)
                .help("End the video at the playhead and cut everything after it (O)")
            if let cut = editor.selectedCut {
                Text("Removed: \(TimeText.long(cut.start)) – \(TimeText.long(cut.end))")
                    .monospacedDigit()
                Button("Restore") { editor.restoreSelectedCut() }
            } else if let selection = editor.selection {
                Text("Selected: \(TimeText.long(selection.start)) – \(TimeText.long(selection.end))")
                    .monospacedDigit()
                Button("Clear") { editor.clearSelection() }
                    .help("Clear the selection (Esc)")
            } else {
                Text("Drag on the timeline to select a piece to cut")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cut Selection", systemImage: "scissors") { editor.cutSelection() }
                .buttonStyle(.borderedProminent)
                .disabled(editor.selection == nil)
                .help("Remove the selected piece (Delete)")
        }
        .lineLimit(1)
    }

    // MARK: - Zoom

    /// 0 shows the whole recording, 1 shows a few seconds.
    private var zoom: Binding<Double> {
        let shortest = TimelineRange.shortest(editor.duration)
        let steps = log(max(editor.duration, 0.1) / max(shortest, 0.1))
        return Binding(
            get: { steps > 0 ? log(editor.duration / range.length) / steps : 0 },
            set: { value in
                let inView = editor.position >= range.start && editor.position <= range.end
                range.zoom(
                    to: editor.duration / exp(value * steps),
                    around: inView ? editor.position : range.start + range.length / 2,
                    duration: editor.duration
                )
            }
        )
    }

    /// Turns the page when playback leaves the visible part.
    private func follow(_ position: Double) {
        guard editor.isPlaying, position < range.start || position > range.end else { return }
        range.move(to: position, duration: editor.duration)
    }

    // MARK: - Keys

    /// Uses key positions, so the shortcuts also work with a Russian keyboard layout.
    private func startKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    private func stopKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        guard NSApp.modalWindow == nil else { return false }
        // The Z key moves between layouts, so it is matched by letter. "я" is the same key in Cyrillic.
        if flags == .command, ["z", "я"].contains(event.charactersIgnoringModifiers?.lowercased()) {
            if event.modifierFlags.contains(.shift) { editor.redo() } else { editor.undo() }
            return true
        }
        guard flags.isEmpty else { return false }
        let step = event.modifierFlags.contains(.shift) ? 1 : EditorModel.frame
        switch event.keyCode {
        case 49: if !event.isARepeat { editor.togglePlay() }
        case 123: editor.step(-step)
        case 124: editor.step(step)
        case 34: editor.setStart()
        case 31: editor.setEnd()
        case 51, 117: editor.cutSelection()
        case 53: editor.clearSelection()
        default: return false
        }
        return true
    }
}

/// The picture only: the editor has its own controls.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }
}
