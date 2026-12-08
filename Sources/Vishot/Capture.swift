import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noDisplay
    var errorDescription: String? { "Display not found for capture." }
}

@MainActor
enum Capture {
    static func screenUnderMouse() -> NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    private static var keepWarmTimer: Timer?

    static func prewarm() {
        Task.detached { _ = try? await SCWorker.shared.content(refresh: true) }
    }

    /// Refresh the shareable-content cache periodically so the capture daemon stays
    /// warm and the cached app/display handles never go stale (stale handles made
    /// cold captures take seconds and could fail to exclude the overlay).
    static func keepWarm(every interval: TimeInterval = 90) {
        keepWarmTimer?.invalidate()
        keepWarmTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { prewarm() }
        }
        keepWarmTimer?.tolerance = 15
    }

    /// Full-resolution snapshot of one screen, without the cursor or Vishot's own windows.
    /// Screen geometry is read here on the main thread; ScreenCaptureKit runs on
    /// `SCWorker`, off the main thread, so a cold daemon can't freeze the overlay.
    static func snapshot(of screen: NSScreen) async throws -> CGImage {
        let scale = screen.backingScaleFactor
        return try await SCWorker.shared.snapshot(displayID: displayID(of: screen),
                                                  width: Int(screen.frame.width * scale),
                                                  height: Int(screen.frame.height * scale))
    }

    /// Convert a point in a screen's local Cocoa coords to global CG (top-left origin) coords.
    static func globalCGPoint(_ p: CGPoint, on screen: NSScreen) -> CGPoint {
        let primaryHeight = NSScreen.screens[0].frame.height
        return CGPoint(x: screen.frame.minX + p.x, y: primaryHeight - (screen.frame.minY + p.y))
    }
}

/// Owns all ScreenCaptureKit calls, off the main actor.
actor SCWorker {
    static let shared = SCWorker()
    /// SCShareableContent lookup is the slow part (~hundreds of ms); keep one around.
    private var cached: SCShareableContent?

    func content(refresh: Bool = false) async throws -> SCShareableContent {
        if !refresh, let cached { return cached }
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cached = c
        return c
    }

    func snapshot(displayID id: CGDirectDisplayID, width: Int, height: Int) async throws -> CGImage {
        var content = try await content()
        if !content.displays.contains(where: { $0.displayID == id }) { content = try await self.content(refresh: true) }
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplay }
        let pid = ProcessInfo.processInfo.processIdentifier
        var me = content.applications.filter { $0.processID == pid }
        if me.isEmpty {
            // Not in the cached list (e.g. first capture after launch), so nothing would be
            // excluded. Refetch; the overlay draws nothing until the image lands anyway.
            content = try await self.content(refresh: true)
            me = content.applications.filter { $0.processID == pid }
            log.notice("snapshot: refreshed content, self found=\(!me.isEmpty)")
        }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }
}
