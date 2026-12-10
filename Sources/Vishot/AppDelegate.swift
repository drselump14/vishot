import AppKit
import Carbon.HIToolbox
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var overlay: OverlayController?
    private var previousApp: NSRunningApplication?
    private var busy = false
    /// Opts out of App Nap so the hotkey → overlay path isn't throttled after idle.
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder",
                                           accessibilityDescription: "Vishot")
        Config.shared.onChange = { [weak self] in self?.rebuildMenu() }
        Config.shared.start()
        rebuildMenu()

        // ⌘⇧4 / hyper+4 area (vi overlay), ⌘⇧3 / hyper+3 whole screen under mouse.
        // (⌥⇧3/4 belong to yabai space moves in skhd.)
        let cmdShift = cmdKey | shiftKey
        let hyper = cmdKey | shiftKey | optionKey | controlKey
        for mods in [cmdShift, hyper] {
            HotKeyCenter.shared.register(keyCode: kVK_ANSI_4, modifiers: mods) { [weak self] in self?.captureArea() }
            HotKeyCenter.shared.register(keyCode: kVK_ANSI_3, modifiers: mods) { [weak self] in self?.captureScreen() }
        }

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Vishot responds to global capture hotkeys")
        OverlayWindows.prepare()
        Capture.prewarm()
        Capture.keepWarm()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                OverlayWindows.prepare()
                Capture.prewarm()
            }
        }
        // Test hook: `notifyutil`-free trigger via distributed notification.
        DistributedNotificationCenter.default().addObserver(forName: .init("dev.local.vishot.captureArea"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureArea() }
        }
    }

    // MARK: - Menu

    private func rebuildMenu() {
        let menu = NSMenu()
        let area = NSMenuItem(title: "Capture Area", action: #selector(captureArea), keyEquivalent: "4")
        area.keyEquivalentModifierMask = [.command, .shift]
        let full = NSMenuItem(title: "Capture Screen", action: #selector(captureScreen), keyEquivalent: "3")
        full.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(area)
        menu.addItem(full)
        menu.addItem(.separator())

        let after = NSMenuItem(title: "After Capture (⏎ / mouse)", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for mode in AfterCapture.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(setAfterCapture(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.state = Settings.afterCapture == mode ? .on : .off
            sub.addItem(item)
        }
        after.submenu = sub
        menu.addItem(after)
        let always = NSMenuItem(title: "Always Save to Folder", action: #selector(toggleAlwaysSave), keyEquivalent: "")
        always.state = Settings.alwaysSave ? .on : .off
        menu.addItem(always)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folder = Settings.saveDirectory.path.replacingOccurrences(of: home, with: "~")
        menu.addItem(NSMenuItem(title: "Save Folder: \(folder)…", action: #selector(chooseFolder), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Save Folder", action: #selector(openFolder), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Edit Config File…", action: #selector(editConfig), keyEquivalent: ","))

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Vishot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        for item in sub.items { item.target = self }
        statusItem.menu = menu
    }

    @objc private func setAfterCapture(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = AfterCapture(rawValue: raw) {
            Settings.afterCapture = mode
            rebuildMenu()
        }
    }

    @objc private func chooseFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Settings.saveDirectory
        if panel.runModal() == .OK, let url = panel.url { Settings.saveDirectory = url }
        rebuildMenu()
    }

    @objc private func editConfig() { Config.shared.openInEditor() }

    @objc private func toggleAlwaysSave() {
        Settings.alwaysSave.toggle()
        rebuildMenu()
    }

    @objc private func openFolder() {
        let dir = Settings.saveDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            alert("Launch at Login failed", error.localizedDescription)
        }
        rebuildMenu()
    }

    // MARK: - Capture

    @objc func captureArea() {
        log.notice("captureArea triggered overlayOpen=\(overlay != nil)")
        guard overlay == nil else { return }
        let t0 = Date()
        previousApp = NSWorkspace.shared.frontmostApplication
        let screen = Capture.screenUnderMouse()
        let controller = OverlayController(screen: screen)
        controller.onDone = { action, cropped in
            self.overlay = nil
            self.restoreFocus()
            if let cropped { self.deliver(cropped, action: action, screen: screen) }
            Capture.prewarm()
        }
        overlay = controller
        controller.show()
        log.notice("overlay shown in \(Date().timeIntervalSince(t0) * 1000)ms")
        Task { @MainActor in
            do {
                let image = try await Capture.snapshot(of: screen)
                log.notice("snapshot ready in \(Date().timeIntervalSince(t0) * 1000)ms")
                controller.setImage(image)
            } catch {
                controller.fail()
                permissionHint(error)
            }
        }
    }

    @objc func captureScreen() {
        guard !busy, overlay == nil else { return }
        busy = true
        let screen = Capture.screenUnderMouse()
        Task { @MainActor in
            defer { busy = false }
            do {
                let image = try await Capture.snapshot(of: screen)
                deliver(image, action: .defaultAction, screen: screen)
            } catch {
                permissionHint(error)
            }
        }
    }

    private func restoreFocus() {
        if let app = previousApp, app != NSRunningApplication.current { app.activate() }
        previousApp = nil
    }

    private func deliver(_ image: CGImage, action: FinishAction, screen: NSScreen) {
        guard action != .cancel else { return }
        let scale = screen.backingScaleFactor
        let mode = Settings.afterCapture
        let copy = action == .copy || (action == .defaultAction && mode != .save)
        let save = Settings.alwaysSave || action == .save || (action == .defaultAction && mode != .copy)
        do {
            if copy { Output.copy(image, scale: scale) }
            log.notice("deliver action=\(action) copy=\(copy) save=\(save) \(image.width)x\(image.height) pbChange=\(NSPasteboard.general.changeCount)")
            let url = save ? try Output.save(image, scale: scale) : nil
            if action == .edit {
                try Output.openInEditor(image, scale: scale, savedAt: url)
                return
            }
            let size = "\(image.width)×\(image.height)"
            let msg = copy && save ? "Copied & saved \(size)" : copy ? "Copied \(size)"
                : "Saved \(url?.lastPathComponent ?? size)"
            Toast.show(msg, image: image, on: screen)
        } catch {
            alert("Vishot couldn't save the capture", error.localizedDescription)
        }
    }

    private func permissionHint(_ error: Error) {
        alert("Screen capture failed",
              "\(error.localizedDescription)\n\nGrant Vishot access in System Settings → Privacy & Security → Screen & System Audio Recording, then try again.")
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
