import AppKit
import SwiftUI

@main
struct ScreenRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var permission = ScreenPermission()
    @StateObject private var recorder = RecorderModel()
    @StateObject private var editor = EditorModel()

    var body: some Scene {
        Window("ScreenRecorder", id: "main") {
            ContentView()
                .environmentObject(permission)
                .environmentObject(recorder)
                .environmentObject(editor)
                .frame(minWidth: 520, minHeight: 400)
                .onAppear {
                    appDelegate.recorder = recorder
                    appDelegate.editor = editor
                }
        }
        .commands {
            // Always enabled: SwiftUI does not refresh disabled menu items reliably.
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { editor.undo() }
                    .keyboardShortcut("z")
                Button("Redo") { editor.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
        }
    }
}

/// Makes sure a running recording is saved before the app quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var recorder: RecorderModel?
    var editor: EditorModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let isRecording = recorder.map { $0.phase != .idle } ?? false
        let isRecordingVoice = editor.map { $0.voice != .idle } ?? false
        guard isRecording || isRecordingVoice else { return .terminateNow }
        Task { @MainActor in
            await recorder?.finishBeforeQuit()
            await editor?.finishBeforeQuit()
            NSApplication.shared.terminate(nil)
        }
        return .terminateCancel
    }
}
