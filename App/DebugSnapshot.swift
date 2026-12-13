#if DEBUG
import AppKit

/// With `-snapshot YES`, saves a picture of the window every two seconds to the app's temporary folder,
/// so the interface can be checked without bringing the app to the front. Not part of release builds.
enum DebugSnapshot {
    static func startIfAsked() {
        guard UserDefaults.standard.bool(forKey: "snapshot") else { return }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            guard let view = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView?.superview,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL.temporaryDirectory.appending(path: "window.png"))
        }
    }
}
#endif
