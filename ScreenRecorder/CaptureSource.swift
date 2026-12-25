import AppKit
import ScreenCaptureKit

/// A screen or a window that can be recorded.
struct CaptureSource: Identifiable {
    enum Kind {
        case display(SCDisplay, ownApps: [SCRunningApplication])
        case window(SCWindow)
    }

    let id: String
    let name: String
    let kind: Kind

    var isDisplay: Bool {
        if case .display = kind { return true }
        return false
    }

    var windowID: CGWindowID? {
        if case .window(let window) = kind { return window.windowID }
        return nil
    }

    /// Hidden and minimized windows still exist. Some apps also keep a closed window in memory,
    /// and macOS does not tell it apart from a minimized one, so it counts as existing too.
    static func windowExists(_ id: CGWindowID) -> Bool {
        var ids = [UnsafeRawPointer(bitPattern: UInt(id))]
        let list = CFArrayCreate(nil, &ids, 1, nil)
        let found = list.flatMap { CGWindowListCreateDescriptionFromArray($0) } as? [Any]
        return found.map { !$0.isEmpty } ?? true
    }

    /// This app's own window is left out of full-screen recordings.
    func makeFilter() -> SCContentFilter {
        switch kind {
        case .display(let display, let ownApps):
            return SCContentFilter(
                display: display,
                excludingApplications: ownApps,
                exceptingWindows: []
            )
        case .window(let window):
            return SCContentFilter(desktopIndependentWindow: window)
        }
    }

    @MainActor
    static func loadAll() async throws -> [CaptureSource] {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: true
        )
        let ownID = Bundle.main.bundleIdentifier ?? ""
        let ownApps = content.applications.filter { $0.bundleIdentifier == ownID }

        let displays = content.displays.map { display in
            CaptureSource(
                id: "display-\(display.displayID)",
                name: screenName(for: display.displayID),
                kind: .display(display, ownApps: ownApps)
            )
        }

        var windows: [CaptureSource] = []
        for window in content.windows {
            guard window.windowLayer == 0,
                  window.frame.width >= 100, window.frame.height >= 100,
                  let title = window.title, !title.isEmpty,
                  let app = window.owningApplication,
                  app.bundleIdentifier != ownID
            else { continue }
            windows.append(CaptureSource(
                id: "window-\(window.windowID)",
                name: "\(app.applicationName): \(title)",
                kind: .window(window)
            ))
        }
        return displays + windows
    }

    @MainActor
    private static func screenName(for displayID: CGDirectDisplayID) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == displayID
        }
        return screen?.localizedName ?? "Screen \(displayID)"
    }
}
