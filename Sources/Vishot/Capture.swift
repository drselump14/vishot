import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noDisplay
    var errorDescription: String? { "Display not found for capture." }
}

@MainActor
enum Capture {
    /// SCShareableContent lookup is the slow part (~hundreds of ms); keep one around.
    private static var cached: SCShareableContent?

    static func screenUnderMouse() -> NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    static func prewarm() {
        Task { _ = try? await content(refresh: true) }
    }

    private static func content(refresh: Bool = false) async throws -> SCShareableContent {
        if !refresh, let cached { return cached }
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cached = c
        return c
    }

    /// Full-resolution snapshot of one screen, without the cursor or Vishot's own windows.
    static func snapshot(of screen: NSScreen) async throws -> CGImage {
        let id = displayID(of: screen)
        var content = try await content()
        if !content.displays.contains(where: { $0.displayID == id }) { content = try await self.content(refresh: true) }
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplay }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        cfg.width = Int(screen.frame.width * scale)
        cfg.height = Int(screen.frame.height * scale)
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    /// Convert a point in a screen's local Cocoa coords to global CG (top-left origin) coords.
    static func globalCGPoint(_ p: CGPoint, on screen: NSScreen) -> CGPoint {
        let primaryHeight = NSScreen.screens[0].frame.height
        return CGPoint(x: screen.frame.minX + p.x, y: primaryHeight - (screen.frame.minY + p.y))
    }
}
