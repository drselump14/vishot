import AppKit

/// Small non-activating HUD in the bottom-right corner: thumbnail + message.
@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ message: String, image: CGImage? = nil, on screen: NSScreen) {
        panel?.orderOut(nil)
        hideWork?.cancel()

        let thumbSide: CGFloat = 56
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.sizeToFit()

        let hasThumb = image != nil
        let width = (hasThumb ? thumbSide + 12 : 0) + label.frame.width + 28
        let height = hasThumb ? thumbSide + 16 : 36
        let frame = CGRect(x: screen.visibleFrame.maxX - width - 16,
                           y: screen.visibleFrame.minY + 16,
                           width: width, height: height)

        let p = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let fx = NSVisualEffectView(frame: CGRect(origin: .zero, size: frame.size))
        fx.material = .hudWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        fx.layer?.masksToBounds = true

        var x: CGFloat = 14
        if let image {
            let iv = NSImageView(frame: CGRect(x: 10, y: 8, width: thumbSide, height: thumbSide))
            iv.image = NSImage(cgImage: image, size: .zero)
            iv.imageScaling = .scaleProportionallyUpOrDown
            fx.addSubview(iv)
            x = 10 + thumbSide + 12
        }
        label.frame.origin = CGPoint(x: x, y: (height - label.frame.height) / 2)
        fx.addSubview(label)
        p.contentView = fx
        p.alphaValue = 1
        p.orderFrontRegardless()
        panel = p

        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                p.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated { p.orderOut(nil) }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}
