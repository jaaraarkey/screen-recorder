import SwiftUI

struct RecorderView: View {
    @EnvironmentObject private var recorder: RecorderModel
    @EnvironmentObject private var editor: EditorModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 20) {
            if recorder.phase == .idle || recorder.phase == .starting {
                setup
            } else {
                progress
            }
            recordButton
            result
        }
        .task { await recorder.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await recorder.refresh() }
            }
        }
    }

    private var setup: some View {
        Form {
            Picker("Record", selection: $recorder.selectedID) {
                Section("Screens") {
                    ForEach(recorder.sources.filter { $0.isDisplay }) { source in
                        Text(source.name).tag(Optional(source.id))
                    }
                }
                Section("Windows") {
                    ForEach(recorder.sources.filter { !$0.isDisplay }) { source in
                        Text(source.name).tag(Optional(source.id))
                    }
                }
            }
            LabeledContent("Save to") {
                HStack {
                    Text(recorder.folderText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { recorder.chooseFolder() }
                }
            }
            if let free = recorder.freeBytes {
                LabeledContent("Free space", value: free.formatted(.byteCount(style: .file)))
            }
        }
        .formStyle(.grouped)
        .disabled(recorder.phase != .idle)
    }

    private var progress: some View {
        VStack(spacing: 8) {
            Label("Recording", systemImage: "record.circle")
                .font(.title2.bold())
                .foregroundStyle(.red)
            if let startedAt = recorder.startedAt {
                Text(startedAt, style: .timer)
                    .font(.system(size: 40, weight: .medium).monospacedDigit())
            }
            if let free = recorder.freeBytes {
                Text("\(free.formatted(.byteCount(style: .file))) free")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var recordButton: some View {
        switch recorder.phase {
        case .idle:
            Button("Start Recording") { Task { await recorder.start() } }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!recorder.canStart)
        case .starting:
            ProgressView("Starting…")
        case .recording:
            Button("Stop Recording") { Task { await recorder.stop() } }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
        case .finishing:
            ProgressView("Saving…")
        }
    }

    @ViewBuilder
    private var result: some View {
        if let message = recorder.message {
            Text(message)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        }
        if let file = recorder.lastFile {
            HStack {
                Text("Saved: \(file.lastPathComponent)")
                Button("Show in Finder") { recorder.showLastFile() }
                Button("Edit") { Task { await editor.open(file, in: recorder.folder) } }
            }
        }
    }
}
