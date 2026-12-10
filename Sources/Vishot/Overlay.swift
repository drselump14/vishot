import AppKit

/// Non-activating panel: takes key focus even if the app isn't frontmost
/// (only while `interactive`, so the idle, invisible window never takes keys).
final class OverlayWindow: NSPanel {
    var interactive = false
    override var canBecomeKey: Bool { interactive }
    override var canBecomeMain: Bool { interactive }
}

/// One full-screen overlay window per display, made once and kept on screen at
/// alpha 0 between captures. A fresh 4K/5K window costs WindowServer a ~130 MB
/// surface; when it is busy (mouse moving, memory pressure) that froze the main
/// thread for ~1.75 s before anything appeared. Keeping it also keeps Vishot in
/// ScreenCaptureKit's on-screen app list, so the overlay is always excluded.
@MainActor
enum OverlayWindows {
    private static var windows: [CGDirectDisplayID: OverlayWindow] = [:]

    /// Make (or refit) a window for every screen; drop ones for screens that are gone.
    static func prepare() {
        let ids = Set(NSScreen.screens.map(Capture.displayID(of:)))
        for (id, w) in windows where !ids.contains(id) {
            w.orderOut(nil)
            windows[id] = nil
        }
        for screen in NSScreen.screens { _ = window(for: screen) }
    }

    static func window(for screen: NSScreen) -> OverlayWindow {
        let id = Capture.displayID(of: screen)
        if let w = windows[id] {
            if w.frame != screen.frame { w.setFrame(screen.frame, display: false) }
            return w
        }
        let w = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        w.setFrame(screen.frame, display: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.becomesKeyOnlyIfNeeded = false
        w.hidesOnDeactivate = false
        w.acceptsMouseMovedEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        park(w)
        w.orderFrontRegardless()
        windows[id] = w
        return w
    }

    /// Idle state: invisible, click-through, no content, never key.
    static func park(_ w: OverlayWindow) {
        w.interactive = false
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.contentView = NSView(frame: CGRect(origin: .zero, size: w.frame.size))
    }
}

/// One full-screen overlay on the screen under the mouse. Shows at once over the
/// live screen; the frozen snapshot is filled in when the capture lands.
@MainActor
final class OverlayController {
    let screen: NSScreen
    private let window: OverlayWindow
    private let view: OverlayView
    private var cursorHidden = false
    private var pending: (FinishAction, CGRect)?
    private var finished = false
    private var resignObserver: NSObjectProtocol?
    private var reclaims = 0

    /// Called once with the cropped image (nil on cancel).
    var onDone: ((FinishAction, CGImage?) -> Void)?

    init(screen: NSScreen) {
        self.screen = screen
        let local = CGRect(origin: .zero, size: screen.frame.size)
        let mouse = NSEvent.mouseLocation
        let start = CGPoint(x: mouse.x - screen.frame.minX, y: mouse.y - screen.frame.minY)
        view = OverlayView(frame: local, scale: screen.backingScaleFactor, cursor: start)

        window = OverlayWindows.window(for: screen)
        window.contentView = view

        view.onCursorMoved = { [weak self] p in self?.warpPointer(to: p) }
        // If something steals key focus while the overlay is up, keys (y, esc…) stop
        // arriving and the overlay looks frozen. Take focus back.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reclaimFocus() }
        }
        view.onFinish = { [weak self] action, rect in self?.finish(action, rect) }
    }

    func show() {
        window.interactive = true
        window.ignoresMouseEvents = false
        window.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSCursor.hide()
        cursorHidden = true
        logFocus("show")
        // Activation can lag behind the hotkey; re-assert focus shortly after.
        for delay in [0.05, 0.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.finished else { return }
                if !self.window.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    self.window.makeKeyAndOrderFront(nil)
                }
                if self.window.firstResponder !== self.view { self.window.makeFirstResponder(self.view) }
                self.logFocus("recheck \(delay)")
            }
        }
    }

    private func reclaimFocus() {
        guard !finished, window.interactive else { return }
        logFocus("resignedKey")
        reclaims += 1
        guard reclaims <= 20 else { return }  // don't fight forever
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.finished, self.window.interactive, !self.window.isKeyWindow else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.window.makeKeyAndOrderFront(nil)
            self.window.makeFirstResponder(self.view)
            self.logFocus("reclaimed")
        }
    }

    private func logFocus(_ tag: String) {
        log.notice("\(tag): appActive=\(NSApp.isActive) isKey=\(self.window.isKeyWindow) firstResponderIsView=\(self.window.firstResponder === self.view) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
    }

    func setImage(_ image: CGImage) {
        view.image = image
        if let (action, rect) = pending {
            pending = nil
            deliver(action, rect, image)
        }
    }

    func fail() {
        guard !finished else { return }
        close()
        finished = true
        onDone?(.cancel, nil)
    }

    /// Move the real pointer along with the vi crosshair.
    private func warpPointer(to p: CGPoint) {
        CGWarpMouseCursorPosition(Capture.globalCGPoint(p, on: screen))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func finish(_ action: FinishAction, _ rect: CGRect) {
        guard !finished else { return }
        close()
        if action == .cancel { finished = true; onDone?(.cancel, nil); return }
        if let image = view.image { deliver(action, rect, image) } else { pending = (action, rect) }
    }

    private func deliver(_ action: FinishAction, _ rect: CGRect, _ image: CGImage) {
        finished = true
        let s = CGFloat(image.width) / view.bounds.width
        let px = CGRect(x: rect.minX * s,
                        y: (view.bounds.height - rect.maxY) * s,
                        width: rect.width * s,
                        height: rect.height * s).integral
        onDone?(action, image.cropping(to: px))
    }

    func close() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
        if cursorHidden { NSCursor.unhide(); cursorHidden = false }
        window.resignKey()
        OverlayWindows.park(window)
    }
}
