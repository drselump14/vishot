import AppKit

enum AfterCapture: String, CaseIterable {
    case copy, save, copyAndSave

    var title: String {
        switch self {
        case .copy: "Copy to Clipboard"
        case .save: "Save to Folder"
        case .copyAndSave: "Copy and Save"
        }
    }
}

/// Backed by ~/.config/vishot/config.toml (see Config).
@MainActor
enum Settings {
    private static var cfg: Config { Config.shared }

    /// Save every capture to the save folder, whatever the action.
    static var alwaysSave: Bool {
        get { (cfg.values["always_save"] ?? "true").lowercased() != "false" }
        set { cfg.set("always_save", newValue ? "true" : "false") }
    }

    static var afterCapture: AfterCapture {
        get { AfterCapture(rawValue: cfg.values["after_capture"] ?? "") ?? .copy }
        set { cfg.set("after_capture", "\"\(newValue.rawValue)\"") }
    }

    static var saveDirectory: URL {
        get {
            let path = cfg.values["save_dir"].flatMap { $0.isEmpty ? nil : $0 } ?? "~/Pictures/Vishot"
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        set { cfg.set("save_dir", "\"\(Config.tilde(newValue.path))\"") }
    }
}

@MainActor
enum Output {
    /// PNG with DPI metadata so Retina captures paste at point size.
    static func pngData(_ image: CGImage, scale: CGFloat) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        return rep.representation(using: .png, properties: [:])
    }

    static func copy(_ image: CGImage, scale: CGFloat) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        pb.declareTypes([.png, .tiff], owner: nil)
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    static func fileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Vishot \(f.string(from: Date())).png"
    }

    @discardableResult
    static func save(_ image: CGImage, scale: CGFloat, in dir: URL? = nil) throws -> URL {
        let dir = dir ?? Settings.saveDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName())
        guard let data = pngData(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
        return url
    }

    /// Open in the default image app (Preview → Markup) — the editor only on demand.
    /// Saved copy when one exists, else a temp file.
    static func openInEditor(_ image: CGImage, scale: CGFloat, savedAt saved: URL? = nil) throws {
        let url = try saved ?? save(image, scale: scale,
                                   in: FileManager.default.temporaryDirectory.appendingPathComponent("Vishot", isDirectory: true))
        NSWorkspace.shared.open(url)
    }
}
