import AppKit
import SwiftUI

@main
struct ScreenRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var permission = ScreenPermission()
    @StateObject private var recorder = RecorderModel()

    var body: some Scene {
        Window("ScreenRecorder", id: "main") {
            ContentView()
                .environmentObject(permission)
                .environmentObject(recorder)
                .frame(minWidth: 520, minHeight: 400)
                .onAppear { appDelegate.recorder = recorder }
        }
    }
}

/// Makes sure a running recording is saved before the app quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var recorder: RecorderModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recorder, recorder.phase != .idle else { return .terminateNow }
        Task { @MainActor in
            await recorder.finishBeforeQuit()
            NSApplication.shared.terminate(nil)
        }
        return .terminateCancel
    }
}
