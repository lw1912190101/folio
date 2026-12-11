import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var permissionTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    let navigation = SettingsNavigation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = Settings.shared.appearance.nsAppearance
        installMainMenu()

        // Install menu bar status item immediately for instant launch responsiveness.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        // Compile currently assigned effects first, then the remaining library in parallel across CPU cores.
        let priorityIDs = Set(Settings.shared.assignments.values.compactMap(\.effectID))
            .union(Settings.shared.appOverrides.values.compactMap(\.effectID))
        EffectLibrary.shared.loadAll(priorityIDs: priorityIDs)
        EffectLibrary.shared.startWatching()

        Publishers.Merge(
            Settings.shared.$enabled.map { _ in () },
            Settings.shared.$pausedUntil.map { _ in () }
        )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusIcon() }
            .store(in: &cancellables)

        Settings.shared.$language
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.installMainMenu() }
            .store(in: &cancellables)

        Settings.shared.$globalShortcutEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in self?.configureGlobalShortcut(enabled) }
            .store(in: &cancellables)
        configureGlobalShortcut(Settings.shared.globalShortcutEnabled)

        // `Exit --preview <effect-id>`: play one effect on the demo window, then quit.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--preview"), i + 1 < args.count {
            let id = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let e = EffectLibrary.shared.effect(id: id) else { print("no effect \(id)"); exit(2) }
                EffectLibrary.shared.compile(e, synchronously: true)
                ExitEngine.shared.overlay.prewarm()
                ExitEngine.shared.preview(e)
                DispatchQueue.main.asyncAfter(deadline: .now() + e.meta.duration / Settings.shared.speed + 0.6) { exit(0) }
            }
            return
        }

        if AX.isTrusted() {
            ExitEngine.shared.start()
        } else {
            openSettings(tab: .diagnostics)
            waitForAccessibility()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        GlobalHotKey.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(tab: nil)
        return true
    }

    private func configureGlobalShortcut(_ enabled: Bool) {
        GlobalHotKey.shared.configure(enabled: enabled) { [weak self] in
            self?.toggleWithHUD()
        }
    }

    private func toggleWithHUD() {
        let s = Settings.shared
        if s.pausedUntil != nil {
            s.resumeFromPause()
        } else {
            s.enabled.toggle()
            StatusHUD.shared.show(
                symbol: s.enabled ? "sparkles" : "pause.circle.fill",
                title: s.enabled ? T("Folio · Effects On", "Folio · 特效已开启") : T("Folio · Effects Off", "Folio · 特效已关闭"),
                subtitle: GlobalHotKey.shortcutDisplay,
                tint: s.enabled ? .green : .orange
            )
        }
    }

    private func waitForAccessibility() {
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard AX.isTrusted() else { return }
            t.invalidate()
            self?.permissionTimer = nil
            ExitEngine.shared.start()
        }
    }

    /// Exit shows no menu bar of its own, but the Settings window's shortcuts (⌘W, ⌘M, ⌘Q,
    /// cut / copy / paste / undo in editors) still come from the main menu.
    private func installMainMenu() {
        let main = NSMenu()
        func item(_ title: String, _ action: Selector, _ key: String,
                  _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = modifiers
            i.target = target
            return i
        }
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
        }
        add("Folio", [
            item(T("Settings…", "设置…"), #selector(openSettingsAction), ",", target: self),
            item(T("Check for Updates…", "检查更新…"), #selector(checkForUpdatesAction), "", target: self),
            .separator(),
            item(T("Quit Folio", "退出 Folio"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        add(T("Edit", "编辑"), [
            item(T("Undo", "撤销"), Selector(("undo:")), "z"),
            item(T("Redo", "重做"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(T("Cut", "剪切"), #selector(NSText.cut(_:)), "x"),
            item(T("Copy", "拷贝"), #selector(NSText.copy(_:)), "c"),
            item(T("Paste", "粘贴"), #selector(NSText.paste(_:)), "v"),
            item(T("Select All", "全选"), #selector(NSText.selectAll(_:)), "a"),
        ])
        add(T("Window", "窗口"), [
            item(T("Close", "关闭"), #selector(NSWindow.performClose(_:)), "w"),
            item(T("Minimize", "最小化"), #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = main
    }

    private func updateStatusIcon() {
        let active = Settings.shared.isEffectivelyEnabled
        let name = active ? "square.2.layers.3d.top.filled" : "square.2.layers.3d"
        let desc = active ? T("Folio · Active", "Folio · 运行中") : T("Folio · Paused", "Folio · 已暂停")
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: desc)?.withSymbolConfiguration(cfg)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = !active
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = Settings.shared

        let shortcutHint = s.globalShortcutEnabled ? "  (\(GlobalHotKey.shortcutDisplay))" : ""
        let toggle = NSMenuItem(title: T("Effects On", "特效已开启") + shortcutHint, action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.state = s.isEffectivelyEnabled ? .on : .off
        toggle.target = self
        menu.addItem(toggle)

        if let until = s.pausedUntil, until > Date() {
            let mins = max(1, Int(ceil(until.timeIntervalSinceNow / 60)))
            let resume = NSMenuItem(title: T("Paused (\(mins) min left) — Resume", "已暂停（剩余 \(mins) 分钟）— 恢复"),
                                    action: #selector(resumeNow), keyEquivalent: "")
            resume.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
            resume.target = self
            menu.addItem(resume)
        } else if s.enabled {
            let pauseItem = NSMenuItem(title: T("Pause Temporarily", "临时暂停"), action: nil, keyEquivalent: "")
            pauseItem.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
            let pauseMenu = NSMenu()
            for (mins, label) in [(30, T("For 30 minutes", "暂停 30 分钟")),
                                  (60, T("For 1 hour", "暂停 1 小时")),
                                  (180, T("For 3 hours", "暂停 3 小时"))] {
                let it = NSMenuItem(title: label, action: #selector(pauseForMinutes(_:)), keyEquivalent: "")
                it.tag = mins
                it.target = self
                pauseMenu.addItem(it)
            }
            pauseItem.submenu = pauseMenu
            menu.addItem(pauseItem)
        }

        if !AX.isTrusted() {
            let warn = NSMenuItem(title: T("⚠︎ Grant Accessibility Permission…", "⚠︎ 需要开启辅助功能权限…"), action: #selector(openDiagnostics), keyEquivalent: "")
            warn.target = self
            menu.addItem(warn)
        } else if !SnapshotService.hasPermission {
            let hint = NSMenuItem(title: T("Enable Screen Recording for Real Windows…", "开启录屏权限以使用真实窗口画面…"), action: #selector(openDiagnostics), keyEquivalent: "")
            hint.image = NSImage(systemSymbolName: "rectangle.dashed.badge.record", accessibilityDescription: nil)
            hint.target = self
            menu.addItem(hint)
        }
        menu.addItem(.separator())

        for event in [WindowEvent.close, .quit, .open, .minimize] {
            let item = NSMenuItem(title: "\(event.title): \(assignmentTitle(s.assignment(for: event)))", action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: event.symbol, accessibilityDescription: nil)
            item.submenu = assignmentMenu(for: event)
            menu.addItem(item)
        }

        let presets = NSMenuItem(title: T("Style Presets", "风格预设"), action: nil, keyEquivalent: "")
        presets.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        let presetsMenu = NSMenu()
        for p in StylePreset.allCases {
            let it = NSMenuItem(title: p.title, action: #selector(applyPreset(_:)), keyEquivalent: "")
            it.representedObject = p.rawValue
            it.toolTip = p.subtitle
            it.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)
            it.target = self
            presetsMenu.addItem(it)
        }
        presets.submenu = presetsMenu
        menu.addItem(presets)

        menu.addItem(.separator())
        let testClose = NSMenuItem(title: T("Test Current Close Effect", "试播当前关闭特效"), action: #selector(testCloseEffect), keyEquivalent: "")
        testClose.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        testClose.target = self
        testClose.isEnabled = s.assignment(for: .close) != .off
        menu.addItem(testClose)

        let preview = NSMenuItem(title: T("Preview Effect", "预览特效"), action: nil, keyEquivalent: "")
        preview.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: nil)
        let pm = NSMenu()
        let exitEffects = EffectLibrary.shared.effects.filter { $0.meta.events != [.open] }
        let openEffects = EffectLibrary.shared.effects.filter { $0.meta.events == [.open] }
        if !exitEffects.isEmpty {
            let h = NSMenuItem(title: T("Closing Effects", "退场特效"), action: nil, keyEquivalent: "")
            h.isEnabled = false
            pm.addItem(h)
            for e in exitEffects { pm.addItem(makePreviewItem(e)) }
        }
        if !openEffects.isEmpty {
            pm.addItem(.separator())
            let h = NSMenuItem(title: T("Opening Effects", "登场特效"), action: nil, keyEquivalent: "")
            h.isEnabled = false
            pm.addItem(h)
            for e in openEffects { pm.addItem(makePreviewItem(e)) }
        }
        preview.submenu = pm
        menu.addItem(preview)

        let folder = NSMenuItem(title: T("Open Custom Effects Folder", "打开自定义特效文件夹"), action: #selector(openFolder), keyEquivalent: "")
        folder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        folder.target = self
        menu.addItem(folder)

        menu.addItem(.separator())
        let updateTitle: String = {
            if let release = MainActor.assumeIsolated({ UpdateChecker.shared.availableRelease }) {
                return T("Update Available (v\(release.version))…", "发现新版本（v\(release.version)）…")
            }
            return T("Check for Updates…", "检查更新…")
        }()
        let checkUpdates = NSMenuItem(title: updateTitle, action: #selector(checkForUpdatesAction), keyEquivalent: "")
        checkUpdates.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        checkUpdates.target = self
        menu.addItem(checkUpdates)

        let settings = NSMenuItem(title: T("Open Folio Studio…", "打开 Folio 工作室…"), action: #selector(openSettingsAction), keyEquivalent: ",")
        settings.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: T("Quit Folio", "退出 Folio"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func makePreviewItem(_ e: Effect) -> NSMenuItem {
        let it = NSMenuItem(title: e.meta.displayName, action: #selector(previewEffect(_:)), keyEquivalent: "")
        it.representedObject = e.id
        it.target = self
        it.isEnabled = e.isReady
        it.toolTip = e.meta.displayDescription
        return it
    }

    private func assignmentTitle(_ a: Assignment) -> String {
        switch a {
        case .off: T("Off", "关闭")
        case .random: T("Shuffle", "随机")
        case .effect(let id): EffectLibrary.shared.effect(id: id)?.meta.displayName ?? id
        }
    }

    private func assignmentMenu(for event: WindowEvent) -> NSMenu {
        let m = NSMenu()
        let current = Settings.shared.assignment(for: event)
        func add(_ title: String, _ a: Assignment, tip: String? = nil) {
            let it = NSMenuItem(title: title, action: #selector(assign(_:)), keyEquivalent: "")
            it.toolTip = tip
            it.representedObject = AssignmentBox(event: event, assignment: a)
            it.state = current == a ? .on : .off
            it.target = self
            m.addItem(it)
        }
        add(T("Off", "关闭"), .off)
        add(T("Shuffle", "随机"), .random)
        m.addItem(.separator())
        for e in EffectLibrary.shared.effects where e.meta.events.contains(event) && e.isReady {
            add(e.meta.displayName, .effect(e.id), tip: e.meta.displayDescription)
        }
        return m
    }

    @objc private func toggleEnabled() { toggleWithHUD() }

    @objc private func pauseForMinutes(_ sender: NSMenuItem) {
        Settings.shared.pause(for: TimeInterval(sender.tag * 60))
    }

    @objc private func resumeNow() {
        Settings.shared.resumeFromPause()
    }

    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preset = StylePreset(rawValue: raw) else { return }
        preset.apply(to: Settings.shared)
        StatusHUD.shared.show(symbol: preset.symbol, title: preset.title,
                              subtitle: T("Style preset applied", "已切换风格预设"), tint: preset.tint)
    }

    @objc private func testCloseEffect() {
        guard let e = ExitEngine.shared.chooseEffect(for: .close) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { ExitEngine.shared.preview(e, event: .close) }
    }

    @objc private func assign(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? AssignmentBox else { return }
        Settings.shared.assignments[box.event] = box.assignment
    }

    @objc private func previewEffect(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let e = EffectLibrary.shared.effect(id: id) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { ExitEngine.shared.preview(e) }
    }

    @objc private func openFolder() { NSWorkspace.shared.open(Paths.userEffects) }
    @objc private func openDiagnostics() { openSettings(tab: .diagnostics) }
    @objc private func openSettingsAction() { openSettings(tab: nil) }
    @MainActor @objc private func checkForUpdatesAction() {
        openSettings(tab: .diagnostics)
        UpdateChecker.shared.checkForUpdates()
    }

    func openSettings(tab: SettingsTab?) {
        if let tab { navigation.tab = tab }
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView().environmentObject(navigation))
            let w = FolioWindow(contentViewController: host)
            w.title = "Folio"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.setContentSize(NSSize(width: 940, height: 640))
            w.minSize = NSSize(width: 820, height: 540)
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Folio's own window. Closing or minimizing it (button, ⌘W, ⌘M) waits a moment while the engine
/// photographs it, so its effect starts from the real last frame.
final class FolioWindow: NSWindow {
    private var waiting = false

    override func performClose(_ sender: Any?) {
        hold(.close) { super.performClose(sender) }
    }

    override func performMiniaturize(_ sender: Any?) {
        hold(.minimize) { super.performMiniaturize(sender) }
    }

    private func hold(_ event: WindowEvent, then action: @escaping () -> Void) {
        guard !waiting else { return }
        waiting = true
        ExitEngine.shared.prepareOwnWindow(self, for: event) { [weak self] in
            self?.waiting = false
            action()
        }
    }
}

private final class AssignmentBox: NSObject {
    let event: WindowEvent
    let assignment: Assignment
    init(event: WindowEvent, assignment: Assignment) {
        self.event = event
        self.assignment = assignment
    }
}
