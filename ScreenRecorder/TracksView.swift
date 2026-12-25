import SwiftUI

/// Volume, position and removal of every sound: the video's own and the added ones.
struct TracksView: View {
    @EnvironmentObject private var editor: EditorModel

    private static let rowHeight = 28.0
    private static let mostVisible = 4

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    name("Video sound", icon: "film", isMissing: false)
                    Spacer()
                    volume(nil, editor.edits.videoVolume, isMuted: editor.edits.isVideoMuted, of: "Video sound")
                    // Keeps the volume sliders in one column.
                    Color.clear.frame(width: 24, height: 1)
                }
                .frame(height: Self.rowHeight)
                ForEach(editor.tracks) { track in
                    row(track)
                }
            }
        }
        .frame(height: Double(min(editor.tracks.count + 1, Self.mostVisible)) * Self.rowHeight)
        .disabled(editor.voice != .idle)
    }

    private func row(_ track: AudioTrack) -> some View {
        let isMissing = editor.missingTracks.contains(track.id)
        return HStack(spacing: 10) {
            name(track.name, icon: track.isVoice ? "mic" : "music.note", isMissing: isMissing)
            Spacer()
            Text("Starts at").foregroundStyle(.secondary)
            TimeField(seconds: editor.editedStart(of: track), label: "Start of \(track.name)") {
                editor.moveTrack(track.id, toEdited: $0)
            }
            volume(track.id, track.volume, isMuted: track.isMuted, of: track.name)
            Button("Delete \(track.name)", systemImage: "trash") { editor.deleteTrack(track.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(width: 24)
                .help("Remove this track from the video")
        }
        .frame(height: Self.rowHeight)
        .background(
            editor.selectedTrack == track.id ? Color.accentColor.opacity(0.15) : .clear,
            in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
        .onTapGesture { editor.selectedTrack = track.id }
    }

    private func name(_ text: String, icon: String, isMissing: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isMissing ? "exclamationmark.triangle" : icon)
                .foregroundStyle(isMissing ? .orange : .secondary)
                .frame(width: 18)
            Text(isMissing ? "\(text) (file not found)" : text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.leading, 6)
    }

    private func volume(_ id: UUID?, _ value: Double, isMuted: Bool, of name: String) -> some View {
        HStack(spacing: 6) {
            Button(
                isMuted ? "Unmute \(name)" : "Mute \(name)",
                systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
            ) { editor.toggleMute(id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(width: 22)
                .help(isMuted ? "Unmute" : "Mute")
            Slider(
                value: Binding(get: { value }, set: { editor.dragVolume(id, to: $0) }),
                in: 0...1
            ) {
                Text("Volume of \(name)")
            } onEditingChanged: { isEditing in
                if !isEditing { editor.endDrag() }
            }
            .labelsHidden()
            .frame(width: 110)
            Text(value, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit()
                .frame(width: 42, alignment: .trailing)
        }
        .opacity(isMuted ? 0.5 : 1)
    }
}

/// A time that can be typed, such as 1:05.25.
private struct TimeField: View {
    let seconds: Double
    let label: String
    let onChange: (Double) -> Void

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(label, text: $text)
            .labelsHidden()
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(width: 84)
            .focused($isFocused)
            .onAppear { text = TimeText.long(seconds) }
            .onChange(of: seconds) { _, new in text = TimeText.long(new) }
            .onSubmit { isFocused = false }
            .onChange(of: isFocused) { _, focused in if !focused { commit() } }
            .help("Start of the track in the edited video")
    }

    private func commit() {
        // Unchanged text is skipped, because it is rounded and would shift the track a little.
        if text != TimeText.long(seconds), let time = TimeText.parse(text) { onChange(time) }
        text = TimeText.long(seconds)
    }
}
