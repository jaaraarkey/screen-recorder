import AppKit
import Combine
import CoreGraphics

/// Tracks the macOS screen recording permission. Does not record anything itself.
@MainActor
final class ScreenPermission: ObservableObject {
    enum Status {
        case notAsked
        case denied
        case granted
    }

    @Published private(set) var status: Status = .notAsked
    @Published private(set) var errorText: String?

    private let askedKey = "screenPermissionAsked"

    init() {
        refresh()
    }

    func refresh() {
        if CGPreflightScreenCaptureAccess() {
            status = .granted
        } else if UserDefaults.standard.bool(forKey: askedKey) {
            status = .denied
        } else {
            status = .notAsked
        }
    }

    /// macOS shows the system prompt only on the first request.
    func request() {
        UserDefaults.standard.set(true, forKey: askedKey)
        _ = CGRequestScreenCaptureAccess()
        refresh()
    }

    func openSettings() {
        // Puts the app back on the list if its entry was removed. Otherwise there would be nothing to switch on.
        _ = CGRequestScreenCaptureAccess()
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: address) {
            NSWorkspace.shared.open(url)
        }
    }

    /// macOS may apply a new permission only after a relaunch.
    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL,
            configuration: configuration
        ) { _, error in
            let message = error?.localizedDescription
            Task { @MainActor in
                if let message {
                    self.errorText = "Could not relaunch: \(message)"
                } else {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
    }
}
