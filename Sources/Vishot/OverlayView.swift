import AppKit

/// Debug log at ~/Library/Logs/Vishot.log.
enum log {
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Vishot.log")
    private static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()

    static func notice(_ message: String) {
        let line = "\(fmt.string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

enum FinishAction {
    case cancel, defaultAction, copy, save, edit
}

/// Frozen screenshot with a vi-driven crosshair and selection.
///
/// Keys: h j k l move (20pt), ⇧arrows 50pt, ⌥ + key moves 1px,
/// counts work (`5l`), `0` / `$` left / right edge, `gg` / `G` top / bottom,
/// `c` center, `v` start/stop selection, `o` swap corner, `a` select all,
/// hold `s` slow / `f` fast, `y` copy, `w` save, `e` open in editor, ⏎ default action, `?` help, esc/q quit.
final class OverlayView: NSView {
    /// Frozen snapshot; nil until the capture lands (live screen shows through meanwhile).
    var image: CGImage? { didSet { needsDisplay = true } }
    let scale: CGFloat
    private(set) var cursor: CGPoint
    private(set) var anchor: CGPoint?
    var onFinish: ((FinishAction, CGRect) -> Void)?
    var onCursorMoved: ((CGPoint) -> Void)?

    private var countBuffer = ""
    private var pendingG = false
    /// Held speed modifiers (like Karabiner mouse keys): s = slow, f = fast.
    private var slowHeld = false
    private var fastHeld = false
    private var showHelp = UserDefaults.standard.object(forKey: "showHelp") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showHelp, forKey: "showHelp") }
    }
    private var dragStart: CGPoint?

    init(frame: NSRect, scale: CGFloat, cursor: CGPoint) {
        self.scale = scale
        self.cursor = cursor
        super.init(frame: frame)
        self.cursor = clamp(snap(cursor))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unused") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Image pixels per view point.
    var pixelScale: CGFloat { scale }

    var selection: CGRect? {
        guard let a = anchor else { return nil }
        return CGRect(x: min(a.x, cursor.x), y: min(a.y, cursor.y),
                      width: abs(a.x - cursor.x), height: abs(a.y - cursor.y))
    }

    // MARK: - Cursor

    private func snap(_ p: CGPoint) -> CGPoint {
        let s = pixelScale
        return CGPoint(x: (p.x * s).rounded() / s, y: (p.y * s).rounded() / s)
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    private func setCursor(_ p: CGPoint, warp: Bool = true) {
        cursor = clamp(snap(p))
        needsDisplay = true
        if warp { onCursorMoved?(cursor) }
    }

    private func move(dx: CGFloat, dy: CGFloat, step: CGFloat, count: CGFloat) {
        setCursor(CGPoint(x: cursor.x + dx * step * count, y: cursor.y + dy * step * count))
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if !event.isARepeat { log.notice("keyDown code=\(event.keyCode) chars=\(event.charactersIgnoringModifiers ?? "")") }
        let fine = event.modifierFlags.contains(.option)
        let count = CGFloat(max(Int(countBuffer) ?? 1, 1))

        switch Int(event.keyCode) {
        case 53: finish(.cancel); return                       // esc
        case 36, 76: finish(.defaultAction); return            // return / enter
        case 123: arrow(-1, 0, event, count); return
        case 124: arrow(1, 0, event, count); return
        case 125: arrow(0, -1, event, count); return
        case 126: arrow(0, 1, event, count); return
        default: break
        }

        guard let ch = event.charactersIgnoringModifiers, !ch.isEmpty else { return }

        if ch == "s" || ch == "f" {
            if !event.isARepeat {
                if ch == "s" { slowHeld = true } else { fastHeld = true }
                needsDisplay = true
            }
            return
        }

        if pendingG {
            pendingG = false
            countBuffer = ""
            if ch == "g" { setCursor(CGPoint(x: cursor.x, y: bounds.height)) }
            return
        }

        if let d = ch.first, d.isASCII, d.isNumber, !(d == "0" && countBuffer.isEmpty) {
            countBuffer.append(d)
            needsDisplay = true
            return
        }
        countBuffer = ""

        let (small, _) = steps(fine: fine)

        switch ch {
        case "h": move(dx: -1, dy: 0, step: small, count: count)
        case "l": move(dx: 1, dy: 0, step: small, count: count)
        case "j": move(dx: 0, dy: -1, step: small, count: count)
        case "k": move(dx: 0, dy: 1, step: small, count: count)
        case "0", "^": setCursor(CGPoint(x: 0, y: cursor.y))
        case "$": setCursor(CGPoint(x: bounds.width, y: cursor.y))
        case "g": pendingG = true
        case "G": setCursor(CGPoint(x: cursor.x, y: 0))
        case "c", "M": setCursor(CGPoint(x: bounds.midX, y: bounds.midY))
        case "v", " ":
            anchor = anchor == nil ? cursor : nil
            needsDisplay = true
        case "o":
            if let a = anchor { anchor = cursor; setCursor(a) }
        case "a":
            anchor = .zero
            setCursor(CGPoint(x: bounds.width, y: bounds.height))
        case "y": finish(.copy)
        case "w": finish(.save)
        case "e": finish(.edit)
        case "q": finish(.cancel)
        case "?":
            showHelp.toggle()
            needsDisplay = true
        default: break
        }
    }

    /// (small, big) step in points for the held speed keys / modifiers.
    private func steps(fine: Bool) -> (CGFloat, CGFloat) {
        let px = 1 / pixelScale
        if fine || slowHeld { return (px, px * 10) }
        if fastHeld { return (50, 200) }
        return (20, 50)
    }

    override func keyUp(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "s": slowHeld = false; needsDisplay = true
        case "f": fastHeld = false; needsDisplay = true
        default: break
        }
    }

    private func arrow(_ dx: CGFloat, _ dy: CGFloat, _ e: NSEvent, _ count: CGFloat) {
        countBuffer = ""
        let (small, big) = steps(fine: e.modifierFlags.contains(.option))
        move(dx: dx, dy: dy, step: e.modifierFlags.contains(.shift) ? big : small, count: count)
    }

    /// With no selection, y/s/e/⏎ act on the whole screen.
    private func finish(_ action: FinishAction) {
        if action == .cancel { onFinish?(.cancel, .zero); return }
        let rect = selection ?? bounds
        let minSide = 1 / pixelScale
        guard rect.width >= minSide, rect.height >= minSide else { NSSound.beep(); return }
        onFinish?(action, rect)
    }

    // MARK: - Mouse

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) { setCursor(point(event), warp: false) }

    override func mouseDown(with event: NSEvent) {
        let p = clamp(snap(point(event)))
        dragStart = p
        anchor = p
        setCursor(p, warp: false)
    }

    override func mouseDragged(with event: NSEvent) { setCursor(point(event), warp: false) }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard let start = dragStart else { return }
        if hypot(cursor.x - start.x, cursor.y - start.y) > 3 {
            finish(.defaultAction)
        } else {
            anchor = nil
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) { finish(.cancel) }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Until the frozen snapshot lands, draw nothing visible: if the capture
        // filter ever fails to exclude this window, a crosshair drawn now would be
        // baked into the snapshot and show up as a second guide line. A near-zero
        // fill keeps the window hit-testable for the mouse.
        guard let image else {
            ctx.setFillColor(NSColor.black.withAlphaComponent(1.0 / 255).cgColor)
            ctx.fill(bounds)
            return
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: bounds)

        // Dim everything outside the selection.
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.addRect(bounds)
        if let sel = selection { ctx.addRect(sel) }
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        if let sel = selection {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(sel.insetBy(dx: -0.5, dy: -0.5))
        }

        drawGuides(ctx)
        drawInfo()
        if showHelp { drawHelp() } else { drawHelpHint() }
    }

    private func drawGuides(_ ctx: CGContext) {
        ctx.saveGState()
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.7).cgColor)
        ctx.move(to: CGPoint(x: 0, y: cursor.y + 0.5)); ctx.addLine(to: CGPoint(x: bounds.width, y: cursor.y + 0.5))
        ctx.move(to: CGPoint(x: cursor.x + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: cursor.x + 0.5, y: bounds.height))
        ctx.strokePath()
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.setLineDash(phase: 4, lengths: [4, 4])
        ctx.move(to: CGPoint(x: 0, y: cursor.y + 0.5)); ctx.addLine(to: CGPoint(x: bounds.width, y: cursor.y + 0.5))
        ctx.move(to: CGPoint(x: cursor.x + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: cursor.x + 0.5, y: bounds.height))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Small label next to the cursor: mode, pixel position, selection size, pending count.
    private func drawInfo() {
        let s = pixelScale
        let px = Int(cursor.x * s), py = Int((bounds.height - cursor.y) * s)
        var info = "\(px), \(py)"
        if let sel = selection {
            info += "   \(Int((sel.width * s).rounded())) × \(Int((sel.height * s).rounded()))"
        }
        if !countBuffer.isEmpty { info += "   \(countBuffer)" }
        if pendingG { info += "   g" }
        var mode = anchor == nil ? "NORMAL" : "VISUAL"
        if slowHeld { mode += " SLOW" } else if fastHeld { mode += " FAST" }
        var p = CGPoint(x: cursor.x + 14, y: cursor.y - 32)
        if p.x + 220 > bounds.width { p.x = cursor.x - 234 }
        if p.y < 4 { p.y = cursor.y + 14 }
        drawLabel("\(mode)  \(info)", at: p, accent: anchor != nil)
    }

    private func drawLabel(_ text: String, at p: CGPoint, accent: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let bg = CGRect(x: p.x, y: p.y, width: size.width + 12, height: size.height + 6)
        (accent ? NSColor.systemOrange : NSColor.black).withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
        str.draw(at: CGPoint(x: p.x + 6, y: p.y + 3))
    }

    private static var helpSections: [(title: String, rows: [(keys: String, text: String)])] {
        [
            ("MOVE", [
                ("h j k l", "move 20pt"),
                ("s+hjkl", "hold s: slow (1px)"),
                ("f+hjkl", "hold f: fast (50pt)"),
                ("5 l", "repeat (count)"),
                ("0 $", "left / right edge"),
                ("gg G", "top / bottom edge"),
                ("c", "center"),
            ]),
            ("SELECT", [
                ("v", "start / end selection"),
                ("o", "jump to other corner"),
                ("a", "whole screen"),
                ("drag", "select with mouse"),
            ]),
            ("CAPTURE", [
                ("y", "copy"),
                ("w", "save to folder"),
                ("e", "edit in Preview"),
                ("⏎", Settings.afterCapture.title.lowercased()),
                ("esc q", "cancel"),
                ("?", "hide this help"),
            ]),
        ]
    }

    private func drawHelp() {
        let capFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let textFont = NSFont.systemFont(ofSize: 12.5)
        let titleFont = NSFont.systemFont(ofSize: 10.5, weight: .bold)
        let capAttrs: [NSAttributedString.Key: Any] = [.font: capFont, .foregroundColor: NSColor.black]
        let textAttrs: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: NSColor.white]
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont, .foregroundColor: NSColor.white.withAlphaComponent(0.55), .kern: 1.2,
        ]

        let pad: CGFloat = 18, rowH: CGFloat = 24, titleH: CGFloat = 22, colGap: CGFloat = 32
        let capPadX: CGFloat = 6, capGap: CGFloat = 4, keyTextGap: CGFloat = 10

        func capsWidth(_ keys: String) -> CGFloat {
            let tokens = keys.split(separator: " ")
            return tokens.reduce(0) { $0 + NSAttributedString(string: String($1), attributes: capAttrs).size().width + capPadX * 2 }
                + CGFloat(max(tokens.count - 1, 0)) * capGap
        }

        let sections = Self.helpSections
        let layout = sections.map { sec -> (keysW: CGFloat, textW: CGFloat) in
            let k = sec.rows.map { capsWidth($0.keys) }.max() ?? 0
            let t = sec.rows.map { NSAttributedString(string: $0.text, attributes: textAttrs).size().width }.max() ?? 0
            return (k, t)
        }
        let colWidths = layout.map { $0.keysW + keyTextGap + $0.textW }
        let maxRows = CGFloat(sections.map { $0.rows.count }.max() ?? 0)
        let w = colWidths.reduce(0, +) + colGap * CGFloat(sections.count - 1) + pad * 2
        let h = pad * 2 + titleH + maxRows * rowH

        // Bottom center; jump to top if the crosshair is under it.
        var panel = CGRect(x: (bounds.width - w) / 2, y: 40, width: w, height: h)
        if panel.insetBy(dx: -40, dy: -40).contains(cursor) {
            panel.origin.y = bounds.height - h - 60
        }

        NSColor.black.withAlphaComponent(0.78).setFill()
        let bg = NSBezierPath(roundedRect: panel, xRadius: 12, yRadius: 12)
        bg.fill()
        NSColor.white.withAlphaComponent(0.15).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        var x = panel.minX + pad
        let top = panel.maxY - pad
        for (i, sec) in sections.enumerated() {
            NSAttributedString(string: sec.title, attributes: titleAttrs)
                .draw(at: CGPoint(x: x, y: top - 14))
            for (r, row) in sec.rows.enumerated() {
                let rowY = top - titleH - CGFloat(r + 1) * rowH
                var cx = x
                for token in row.keys.split(separator: " ") {
                    let str = NSAttributedString(string: String(token), attributes: capAttrs)
                    let sz = str.size()
                    let cap = CGRect(x: cx, y: rowY + 3, width: sz.width + capPadX * 2, height: 18)
                    NSColor.white.withAlphaComponent(0.9).setFill()
                    NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
                    str.draw(at: CGPoint(x: cap.minX + capPadX, y: cap.minY + (cap.height - sz.height) / 2))
                    cx = cap.maxX + capGap
                }
                let text = NSAttributedString(string: row.text, attributes: textAttrs)
                text.draw(at: CGPoint(x: x + layout[i].keysW + keyTextGap,
                                      y: rowY + 3 + (18 - text.size().height) / 2))
            }
            x += colWidths[i] + colGap
        }
    }

    private func drawHelpHint() {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.8),
        ]
        let str = NSAttributedString(string: "? help", attributes: attrs)
        let sz = str.size()
        let bg = CGRect(x: (bounds.width - sz.width - 16) / 2, y: 24, width: sz.width + 16, height: sz.height + 8)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 6, yRadius: 6).fill()
        str.draw(at: CGPoint(x: bg.minX + 8, y: bg.minY + 4))
    }
}
