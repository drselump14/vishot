import AppKit

/// Non-activating panel: takes key focus even if the app isn't frontmost.
final class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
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

        window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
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
        guard !finished, window.isVisible else { return }
        logFocus("resignedKey")
        reclaims += 1
        guard reclaims <= 20 else { return }  // don't fight forever
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.finished, self.window.isVisible, !self.window.isKeyWindow else { return }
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
        window.orderOut(nil)
    }
}
