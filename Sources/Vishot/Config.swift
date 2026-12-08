import AppKit

/// ~/.config/vishot/config.toml — flat `key = value` lines (TOML subset).
/// Created with defaults on first launch, re-read when it changes on disk,
/// and written back when a setting is changed from the menu.
@MainActor
final class Config {
    static let shared = Config()

    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/vishot/config.toml")
    private(set) var values: [String: String] = [:]
    private var lastModified: Date?
    private var timer: Timer?
    var onChange: (() -> Void)?

    private static let template = """
    # Vishot config. Edits apply live (checked every 2s); the menu writes here too.

    # Folder for saved captures. ~ is expanded.
    save_dir = "%SAVE_DIR%"

    # Save every capture to save_dir, whatever key finished it (y, ⏎, mouse, e).
    always_save = %ALWAYS_SAVE%

    # What ⏎, mouse drag and ⌘⇧3 do: "copy", "save" or "copyAndSave".
    after_capture = "%AFTER_CAPTURE%"

    """

    func start() {
        if !FileManager.default.fileExists(atPath: url.path) { writeDefaults() }
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { Config.shared.reloadIfChanged() }
        }
    }

    /// First run: seed from any values the menu stored before the config file existed.
    private func writeDefaults() {
        let d = UserDefaults.standard
        let text = Self.template
            .replacingOccurrences(of: "%SAVE_DIR%", with: d.string(forKey: "saveDirectory").map(Self.tilde) ?? "~/Pictures/Vishot")
            .replacingOccurrences(of: "%ALWAYS_SAVE%", with: (d.object(forKey: "alwaysSave") as? Bool ?? true) ? "true" : "false")
            .replacingOccurrences(of: "%AFTER_CAPTURE%", with: d.string(forKey: "afterCapture") ?? "copy")
        write(text)
    }

    private func reloadIfChanged() {
        let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if mod != lastModified { reload() }
    }

    func reload() {
        lastModified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { values = [:]; onChange?(); return }
        var v: [String: String] = [:]
        for raw in text.components(separatedBy: .newlines) {
            let line = Self.stripComment(raw).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            v[key] = value
        }
        values = v
        onChange?()
    }

    /// Set one key, keeping the rest of the file (comments included) as is.
    func set(_ key: String, _ literal: String) {
        var lines = (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        let newLine = "\(key) = \(literal)"
        if let i = lines.firstIndex(where: {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix(key) && t.dropFirst(key.count).trimmingCharacters(in: .whitespaces).hasPrefix("=")
        }) {
            lines[i] = newLine
        } else {
            if lines.last == "" { lines.removeLast() }
            lines.append(newLine)
            lines.append("")
        }
        write(lines.joined(separator: "\n"))
        reload()
    }

    func openInEditor() {
        if let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func write(_ text: String) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func stripComment(_ s: String) -> String {
        var inQuotes = false
        for (i, c) in s.enumerated() {
            if c == "\"" { inQuotes.toggle() }
            if c == "#", !inQuotes { return String(s.prefix(i)) }
        }
        return s
    }

    static func tilde(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
