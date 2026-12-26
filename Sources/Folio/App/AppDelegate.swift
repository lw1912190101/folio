import AppKit
import Combine
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var releaseWindow: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    let navigation = SettingsNavigation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = Settings.shared.appearance.nsAppearance
        SceneController.shared.start()
        PerformanceController.shared.start()
        installMainMenu()

        // Install menu bar status item immediately for instant launch responsiveness.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        EffectLibrary.shared.loadForStartup(full: CommandLine.arguments.contains(UpdateHelper.healthFlag))
        EffectLibrary.shared.startWatching()
        NotificationCenter.default.publisher(for: .folioSceneDidChange)
            .sink { [weak self] _ in self?.updateStatusIcon() }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] note in
                guard let self, let window = note.object as? FolioWindow, window === self.settingsWindow else { return }
                self.scheduleRelease()
            }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: .folioPerformanceDidChange)
            .sink { [weak self] _ in
                guard PerformanceController.shared.current.pressured else { return }
                ThumbnailView.releaseCaches()
                if self?.settingsWindow?.isVisible == false { self?.scheduleRelease() }
                if !UpdateChecker.shared.monitoring {
                    EffectLibrary.shared.trimUnusedPipelines()
                }
            }.store(in: &cancellables)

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

        // `Folio --preview <effect-id>`: play one effect on the demo window, then quit.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--preview"), i + 1 < args.count {
            let id = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let e = EffectLibrary.shared.effect(id: id) else { print("no effect \(id)"); exit(2) }
                EffectLibrary.shared.compile(e, synchronously: true)
                ExitEngine.shared.overlay.prewarm()
                let event: WindowEvent = e.meta.events.contains(.close) ? .close : e.meta.events.first ?? .close
                ExitEngine.shared.preview(e, event: event)
                DispatchQueue.main.asyncAfter(deadline: .now() + e.meta.playbackDuration(speed: Settings.shared.speed(for: event)) + 0.6) { exit(0) }
            }
            return
        }

        UpdateChecker.shared.startIfEnabled()
        PerformanceHistory.shared.start()
        UpdateChecker.shared.$monitoring.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { checking in
                if !checking { EffectLibrary.shared.trimUnusedPipelines() }
            }.store(in: &cancellables)
        // A visible card holds its own shader. Reclaim scrolled-off or dismissed
        // previews even when the studio itself remains open on another page.
        Publishers.MergeMany([
            EffectLibrary.shared.objectWillChange.eraseToAnyPublisher(),
            EffectLibrary.shared.previewReleased.eraseToAnyPublisher(),
            Settings.shared.$assignments.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            Settings.shared.$appOverrides.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            Settings.shared.$excludedApps.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            Settings.shared.$enabled.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            Settings.shared.$shuffleExcluded.dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]).debounce(for: .seconds(4), scheduler: DispatchQueue.main)
            .sink { _ in
                if !UpdateChecker.shared.monitoring { EffectLibrary.shared.trimUnusedPipelines() }
            }.store(in: &cancellables)
        FolderSync.shared.start()
        if args.contains(UpdateHelper.healthFlag) {
            let health = StartupHealth()
            UpdateHelper.acknowledgeWhenReady { health.ready() }
        }
        if AX.isTrusted() {
            ExitEngine.shared.start()
        } else {
            openSettings(tab: .diagnostics)
            waitForAccessibility()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !FolderSync.shared.applying else { NSSound.beep(); return .terminateCancel }
        return ShaderEditingGuard.shared.canProceed() ? .terminateNow : .terminateCancel
    }

    private func scheduleRelease() {
        releaseWindow?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.settingsWindow, !window.isVisible, !window.isMiniaturized,
                  window.attachedSheet == nil, ShaderEditingGuard.shared.editingID == nil else { return }
            window.contentViewController = nil
            window.contentView = nil
            self.settingsWindow = nil
            ThumbnailView.releaseCaches()
            if !UpdateChecker.shared.monitoring { EffectLibrary.shared.trimUnusedPipelines() }
            // Allow AppKit to drain the hosting tree and any last GPU work.
            // Skip if the Studio has reopened or another window is animating.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.settingsWindow == nil,
                      ExitEngine.shared.overlay.activeCount == 0,
                      ShaderEditingGuard.shared.editingID == nil,
                      !UpdateChecker.shared.monitoring, !UpdateChecker.shared.installing else { return }
                ExitEngine.shared.overlay.discardIdlePanels()
                DispatchQueue.global(qos: .utility).async {
                    _ = malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
        releaseWindow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (PerformanceController.shared.current.pressured ? 0.25 : 6), execute: work)
    }

    func applicationWillTerminate(_ notification: Notification) {
        UpdateHelper.markCleanExit()
        UpdateChecker.shared.discard()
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
            MainActor.assumeIsolated { self?.permissionTimer = nil }
            ExitEngine.shared.start()
        }
    }

    /// Folio shows no menu bar of its own, but the Settings window's shortcuts (⌘W, ⌘M, ⌘Q,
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
        let active = Settings.shared.isEffectivelyEnabled && !SceneController.shared.current.pauseEffects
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
        let light = NSMenuItem(title: T("Lightweight Exits", "轻量退场"), action: #selector(toggleLightweight), keyEquivalent: "")
        light.target = self
        light.state = s.lightweightEffects ? .on : .off
        menu.addItem(light)

        let scenes = SceneController.shared
        if !scenes.current.active.isEmpty {
            let name = scenes.current.title + (scenes.current.pauseEffects ? T(" · Paused", " · 暂停中") : "")
            let active = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            active.isEnabled = false
            menu.addItem(active)
        }
        let share = NSMenuItem(title: T("Pause for Sharing", "共享演示时暂停"), action: #selector(toggleShare), keyEquivalent: "")
        share.target = self
        share.state = scenes.manualShare ? .on : .off
        menu.addItem(share)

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
            let item = NSMenuItem(title: "\(event.title): \(menuTitle(for: event))", action: nil, keyEquivalent: "")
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

        let profiles = NSMenuItem(title: T("My Profiles", "我的方案"), action: nil, keyEquivalent: "")
        profiles.image = NSImage(systemSymbolName: "bookmark", accessibilityDescription: nil)
        let sub = NSMenu()
        let current = MotionValues(s)
        for profile in s.profiles {
            let choice = NSMenuItem(title: profile.name, action: #selector(applyProfile(_:)), keyEquivalent: "")
            choice.representedObject = profile.id
            choice.target = self
            choice.toolTip = profile.summary
            choice.state = profile.values == current ? .on : .off
            sub.addItem(choice)
        }
        if !s.profiles.isEmpty { sub.addItem(.separator()) }
        let manage = NSMenuItem(title: T("Manage Profiles…", "管理方案…"), action: #selector(manageProfiles), keyEquivalent: "")
        manage.target = self
        sub.addItem(manage)
        profiles.submenu = sub
        menu.addItem(profiles)

        menu.addItem(.separator())
        let testClose = NSMenuItem(title: T("Test Current Close Effect", "试播当前关闭特效"), action: #selector(testCloseEffect), keyEquivalent: "")
        testClose.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        testClose.target = self
        testClose.isEnabled = !menuCandidates(for: .close).isEmpty
        menu.addItem(testClose)

        let preview = NSMenuItem(title: T("Preview Effect", "预览特效"), action: nil, keyEquivalent: "")
        preview.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: nil)
        let pm = NSMenu()
        pm.autoenablesItems = false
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
            if let version = MainActor.assumeIsolated({ UpdateChecker.shared.upcomingVersion }) {
                return T("Update Available (v\(version))…", "发现新版本（v\(version)）…")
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
        it.isEnabled = e.isSelectable
        it.toolTip = e.meta.displayDescription
        return it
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
        for e in EffectLibrary.shared.effects where e.meta.events.contains(event) && e.isSelectable {
            add(e.meta.displayName, .effect(e.id), tip: e.meta.displayDescription)
        }
        return m
    }

    @objc private func toggleShare() { SceneController.shared.manualShare.toggle() }
    @objc private func manageProfiles() { openSettings(tab: .profiles) }
    @objc private func applyProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let profile = Settings.shared.profiles.first(where: { $0.id == id }) else { return }
        profile.values.apply(to: Settings.shared)
        StatusHUD.shared.show(symbol: "bookmark.fill", title: profile.name,
                              subtitle: T("Profile applied", "已应用方案"), tint: .green)
    }

    @objc private func toggleEnabled() { toggleWithHUD() }
    @objc private func toggleLightweight() { Settings.shared.lightweightEffects.toggle() }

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

    private func menuCandidates(for event: WindowEvent) -> [Effect] {
        let preview = AssignmentPreview(Settings.shared.assignment(for: event), for: event)
        guard preview.canPlay else { return [] }
        if let fixed = preview.fixed { return [fixed] }
        return preview.shuffle
    }

    private func menuTitle(for event: WindowEvent) -> String {
        AssignmentPreview(Settings.shared.assignment(for: event), for: event).title
    }

    @objc private func testCloseEffect() {
        guard let effect = menuCandidates(for: .close).randomElement() else { return }
        EffectLibrary.shared.whenReady(effect) { [weak self] ready in
            guard ready else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard self?.menuCandidates(for: .close).contains(where: { $0 === effect }) == true else { return }
                ExitEngine.shared.preview(effect, event: .close)
            }
        }
    }

    @objc private func assign(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? AssignmentBox else { return }
        Settings.shared.assignments[box.event] = box.assignment
    }

    @objc private func previewEffect(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let e = EffectLibrary.shared.effect(id: id) else { return }
        EffectLibrary.shared.whenReady(e) { ready in
            guard ready else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { ExitEngine.shared.preview(e) }
        }
    }

    @objc private func openFolder() { NSWorkspace.shared.open(Paths.userEffects) }
    @objc private func openDiagnostics() { openSettings(tab: .diagnostics) }
    @objc private func openSettingsAction() { openSettings(tab: nil) }
    @MainActor @objc private func checkForUpdatesAction() {
        openSettings(tab: .diagnostics)
        UpdateChecker.shared.checkForUpdates()
    }

    func openSettings(tab: SettingsTab?) {
        if let tab, tab != navigation.tab {
            guard ShaderEditingGuard.shared.canProceed() else { return }
            navigation.tab = tab
        }
        releaseWindow?.cancel()
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView().environmentObject(navigation))
            let w = FolioWindow(contentViewController: host)
            w.title = "Folio"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1100, height: 850)
            let size = NSSize(width: min(1050, max(874, screen.width - 36)),
                              height: min(776, max(600, screen.height - 32)))
            host.sizingOptions = []
            w.minSize = NSSize(width: 874, height: 600)
            w.setContentSize(size)
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Only delay a confirmed close. Native minimization always starts immediately.
final class FolioWindow: NSWindow {
    private var waiting = false

    override func performClose(_ sender: Any?) {
        guard !waiting, ShaderEditingGuard.shared.canProceed() else { return }
        waiting = true
        ExitEngine.shared.prepareOwnWindow(self, for: .close) { [weak self] in
            self?.waiting = false
            self?.closeAfterCapture(sender)
        }
    }

    private func closeAfterCapture(_ sender: Any?) { super.performClose(sender) }
}

private final class AssignmentBox: NSObject {
    let event: WindowEvent
    let assignment: Assignment
    init(event: WindowEvent, assignment: Assignment) {
        self.event = event
        self.assignment = assignment
    }
}
