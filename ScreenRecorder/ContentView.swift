import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var permission: ScreenPermission
    @EnvironmentObject private var recorder: RecorderModel
    @EnvironmentObject private var editor: EditorModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if editor.project != nil {
            EditorView()
        } else {
            recording
        }
    }

    private var recording: some View {
        VStack(spacing: 16) {
            switch permission.status {
            case .notAsked:
                message(
                    icon: "rectangle.dashed.badge.record",
                    title: "Screen access needed",
                    text: "macOS requires it for recording. Your videos stay on this Mac."
                )
                Button("Allow Screen Recording") { permission.request() }
                    .buttonStyle(.borderedProminent)

            case .denied:
                message(
                    icon: "lock.rectangle",
                    title: "Access is not enabled yet",
                    text: "Turn on ScreenRecorder in the screen recording settings, then relaunch the app. If it is already on, macOS remembers an older version: select it, remove it with the minus button, then click Open Settings again."
                )
                HStack {
                    Button("Open Settings") { permission.openSettings() }
                        .buttonStyle(.borderedProminent)
                    Button("Relaunch") { permission.relaunch() }
                }

            case .granted:
                RecorderView()
            }

            if let errorText = permission.errorText {
                Text(errorText).foregroundStyle(.red)
            }

            // Editing needs no screen permission, so it is offered in every state.
            if recorder.phase == .idle {
                Button("Edit a Recording…") { editor.chooseRecording() }
                    .disabled(editor.isLoading)
                if let text = editor.message {
                    Text(text).foregroundStyle(.red)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { permission.refresh() }
        }
    }

    private func message(icon: String, title: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text(title).font(.title2.bold())
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
        }
    }
}
