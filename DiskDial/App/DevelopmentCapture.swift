#if DEBUG
import AppKit

/// Captures only this app's own view hierarchy for native visual review, never the desktop.
@MainActor
enum DevelopmentCapture {
    private static var scheduled = false
    static func scheduleIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard !scheduled, let index = args.firstIndex(of: "--capture-path"), args.indices.contains(index + 1) else { return }
        scheduled = true
        let path = args[index + 1]
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard let view = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible })?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: path)) }
            if args.contains("--capture-and-exit") { NSApp.terminate(nil) }
        }
    }
}
#endif
