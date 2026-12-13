#if DEBUG
import AppKit

/// With `-snapshot YES`, saves a picture of the window every two seconds to the app's temporary folder,
/// so the interface can be checked without bringing the app to the front. Not part of release builds.
enum DebugSnapshot {
    static func startIfAsked() {
        guard UserDefaults.standard.bool(forKey: "snapshot") else { return }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            for window in NSApp.windows where window.isVisible {
                guard let view = window.contentView?.superview, view.bounds.width > 400, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                let name = window.title.contains("Settings") ? "settings.png" : "window.png"
                try? rep.representation(using: .png, properties: [:])?.write(to: URL.temporaryDirectory.appending(path: name))
            }
        }
    }
}
#endif
