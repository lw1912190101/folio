import AppKit
import Metal
import SwiftUI
import UniformTypeIdentifiers

struct EffectsPane: View {
    @ObservedObject var library = EffectLibrary.shared
    @ObservedObject var settings = Settings.shared

    @EnvironmentObject private var nav: SettingsNavigation
    @StateObject private var artwork = StudioArtwork()
    @State private var search = ""
    @State private var filter: EffectFilter = .all
    @State private var editingEffect: Effect?
    @State private var isDropTargeted = false
    @State private var draftIDs: [String] = []
    @State private var discardID: String?

    private let columns = [GridItem(.adaptive(minimum: 192, maximum: 258), spacing: 18)]

    var body: some View {
        let query = LibraryQuery(search, filter: filter, favorites: settings.favoriteEffects)
        let visibleEffects = query.gallery(library.effects)
        VStack(alignment: .leading, spacing: 16) {
            toolbar(count: visibleEffects.count)
                .padding(.horizontal, 32)
                .padding(.top, 23)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !draftIDs.isEmpty { recoveryBar }
                        if !library.effects.isEmpty && library.effects.allSatisfy({ settings.shuffleExcluded.contains($0.id) }) {
                            HStack {
                                Label(T("Effects set to shuffle won't play until you add a choice.",
                                        "随机池为空，设为随机的事件暂时不播放。"), systemImage: "shuffle")
                                Spacer()
                                Button(T("Include All", "全部加入")) { settings.shuffleExcluded.removeAll() }
                                    .controlSize(.small)
                            }
                            .font(.callout).foregroundStyle(Studio.accent)
                        }
                        if visibleEffects.isEmpty { emptyState }
                        else {
                            LazyVGrid(columns: columns, spacing: 24) {
                                ForEach(visibleEffects) { effect in
                                    EffectCard(effect: effect, cover: artwork.covers[StudioArtwork.style(for: effect.id)],
                                               target: query.target(for: effect.meta.events, preferred: nav.libraryEvent)) {
                                        editingEffect = $0
                                    }
                                    .id(effect.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 2)
                    .padding(.bottom, 28)
                }
                .onAppear {
                    guard let id = nav.libraryEffectID else { return }
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: search) { if let first = visibleEffects.first { proxy.scrollTo(first.id, anchor: .top) } }
                .onChange(of: filter) { if let first = visibleEffects.first { proxy.scrollTo(first.id, anchor: .top) } }
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.doc.fill").font(.system(size: 32)).foregroundStyle(Color.accentColor)
                            Text(T("Drop .metal shader files to import", "拖放 .metal 着色器文件以导入"))
                                .font(.headline)
                        }
                        .padding(20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(16)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { refreshDrafts() }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(item: $editingEffect, onDismiss: refreshDrafts) { effect in
            ShaderEditorSheet(effect: effect)
        }
        .confirmationDialog(T("Discard this recovery draft?", "放弃这份恢复草稿？"),
                            isPresented: Binding(get: { discardID != nil },
                                                 set: { if !$0 { discardID = nil } }),
                            titleVisibility: .visible, presenting: discardID) { id in
            Button(T("Discard", "放弃草稿"), role: .destructive) {
                ShaderDraftStore.shared.remove(id)
                refreshDrafts()
            }
            Button(T("Cancel", "取消"), role: .cancel) {}
        } message: { id in Text("\(id).metal") }
    }

    private func refreshDrafts() {
        if !ThumbnailView.stillFrames { draftIDs = ShaderDraftStore.shared.ids() }
    }

    private var recoveryBar: some View {
        HStack {
            Label(T("Local shader drafts · \(draftIDs.count)", "本机着色器草稿 · \(draftIDs.count)"),
                  systemImage: "doc.badge.clock")
            Spacer()
            Menu(T("Recover…", "恢复草稿…")) {
                ForEach(draftIDs, id: \.self) { id in
                    Menu("\(id).metal") {
                        if let effect = library.effect(id: id), effect.origin == .user {
                            Button(T("Open Draft", "打开草稿")) { editingEffect = effect }
                        }
                        Button(T("Save a Copy", "另存副本")) { recoverCopy(id) }
                        Button(T("Discard…", "放弃草稿…"), role: .destructive) { discardID = id }
                    }
                }
            }.fixedSize().controlSize(.small)
        }
        .font(.callout).foregroundStyle(Studio.accent)
    }

    /// A draft stays recoverable even if its original file was deleted, renamed
    /// or replaced by an updated bundled effect.
    private func recoverCopy(_ id: String) {
        guard let draft = ShaderDraftStore.shared.read(id) else { refreshDrafts(); return }
        do {
            let newID = library.uniqueUserID(base: "\(id)-recovered")
            let url = try library.createUserEffect(id: newID, source: draft.text)
            guard let copy = library.effect(id: newID), copy.url.standardizedFileURL == url.standardizedFileURL else { throw ShaderFile.Conflict.replaced }
            ShaderDraftStore.shared.remove(id)
            refreshDrafts()
            editingEffect = copy
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func toolbar(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(SettingsTab.effects.title).font(Studio.heading).foregroundStyle(Studio.ink)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    ForEach(EffectFilter.allCases) { item in
                        Button { filter = item } label: {
                            Text(item.title).lineLimit(1)
                                .font(.system(size: 13, weight: filter == item ? .medium : .regular))
                                .foregroundStyle(filter == item ? Studio.ink : Studio.muted)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .background(filter == item ? Studio.panel : .clear,
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(filter == item ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(Studio.wash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 10) {
                let exitEvent = nav.libraryEvent == .open ? WindowEvent.close : nav.libraryEvent
                Text(T("\(count) effects · Select to use for \(exitEvent.title) or Open window.",
                       "共 \(count) 款。点击卡片应用到「\(exitEvent.title)」或「打开窗口」。"))
                    .font(.system(size: 12.5)).foregroundStyle(Studio.muted)
                    .lineLimit(2)
                Spacer(minLength: 4)
                LibrarySearch(text: $search).frame(width: 184)
                Menu {
                    Button { createNewEffect() } label: { Label(T("New Shader", "新建着色器"), systemImage: "plus") }
                    Button { importEffect() } label: { Label(T("Import…", "导入…"), systemImage: "square.and.arrow.down") }
                    Button { NSWorkspace.shared.open(Paths.userEffects) } label: {
                        Label(T("Open Custom Effects Folder", "打开自定义特效文件夹"), systemImage: "folder")
                    }
                    Divider()
                    Button { settings.shuffleExcluded.removeAll() } label: {
                        Label(T("Include All in Shuffle", "全部加入随机池"), systemImage: "checkmark.circle")
                    }
                    Button { settings.shuffleExcluded = Set(library.effects.map(\.id)) } label: {
                        Label(T("Clear Shuffle Pool", "清空随机池"), systemImage: "minus.circle")
                    }
                } label: {
                    Image(systemName: "plus.circle").font(.system(size: 18)).foregroundStyle(Studio.accent)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(T("New, import and manage effects", "新建、导入与管理特效"))
                .accessibilityLabel(T("Manage effects", "管理特效"))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: filter == .favorites ? "heart" : "sparkles")
                .font(.system(size: 34, weight: .light)).foregroundStyle(Studio.muted)
            Text(filter == .favorites && search.isEmpty
                 ? T("Select the heart on a card to save an effect here.", "点击卡片上的爱心，即可收藏特效。")
                 : filter == .custom && search.isEmpty
                 ? T("No custom shaders yet. Create one or drop a .metal file here.", "还没有自定义特效，点击「新建着色器」或拖入 .metal 文件即可开始。")
                 : T("No matching effects.", "没有匹配的特效。"))
                .foregroundStyle(.secondary)
            if !search.isEmpty || filter != .all {
                Button(T("Show All Effects", "显示全部特效")) { search = ""; filter = .all }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    private func createNewEffect() {
        let id = library.uniqueUserID(base: "my-effect")
        let name = id.replacingOccurrences(of: "-", with: " ").capitalized
        let src = EffectLibrary.starterTemplate(name: name)
        guard library.saveUserEffect(id: id, source: src) != nil else { return }
        editingEffect = library.effect(id: id)
    }

    private func importEffect() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "metal") ?? .plainText]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
    }

    private func importURLs(_ urls: [URL]) {
        var importedCount = 0
        for url in urls where url.pathExtension.lowercased() == "metal" {
            guard let src = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let stem = url.deletingPathExtension().lastPathComponent
            let id = library.uniqueUserID(base: stem)
            if library.saveUserEffect(id: id, source: src) != nil { importedCount += 1 }
        }
        if importedCount > 0 {
            StatusHUD.shared.show(symbol: "checkmark.circle.fill",
                                  title: T("Imported \(importedCount) shader(s)", "已导入 \(importedCount) 个着色器"),
                                  tint: .green)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                DispatchQueue.main.async { self.importURLs([url]) }
            }
        }
        return matched
    }
}

struct EffectCard: View {
    @ObservedObject var effect: Effect
    @ObservedObject var settings = Settings.shared
    @EnvironmentObject private var nav: SettingsNavigation
    let cover: NSImage?
    let target: WindowEvent?
    var onEdit: (Effect) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var replay = 0
    @State private var confirmDelete = false
    @State private var showParameters = false

    private var inShuffle: Binding<Bool> {
        Binding(get: { !settings.shuffleExcluded.contains(effect.id) },
                set: { on in
                    if on { settings.shuffleExcluded.remove(effect.id) } else { settings.shuffleExcluded.insert(effect.id) }
                })
    }

    private var selected: Bool {
        guard let target else { return false }
        return settings.assignment(for: target) == .effect(effect.id)
    }

    private var hint: String {
        guard let target else { return T("No matching event", "没有兼容的窗口动作") }
        let duration = effect.meta.playbackDuration(speed: settings.speed(for: target))
        let action = T("Apply to \(target.title)", "应用到「\(target.title)」")
        return [action, String(format: "%.2f s", duration), effect.meta.displayDescription].compactMap { $0 }.joined(separator: " · ")
    }

    private func assign(_ event: WindowEvent, returnToOverview: Bool) {
        guard effect.isSelectable, effect.meta.events.contains(event) else { return }
        settings.assignments[event] = .effect(effect.id)
        nav.libraryEvent = event
        if returnToOverview {
            nav.autoplay = settings.isEffectivelyEnabled && !reduceMotion
            nav.select(.overview)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            artwork
                .aspectRatio(1.94, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    LibraryFavorite(effect: effect).padding(9)
                }
                .overlay(alignment: .topLeading) {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Studio.onAccent).frame(width: 25, height: 25)
                            .background(Studio.accent, in: Circle())
                            .padding(9).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if hovering && effect.isSelectable {
                        Button { EffectLibrary.shared.playPreview(effect, event: target) } label: {
                            Image(systemName: "play.fill").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white).frame(width: 28, height: 28)
                                .background(.black.opacity(0.54), in: Circle())
                        }
                        .buttonStyle(.plain).padding(8)
                        .help(T("Play on screen", "在屏幕上试播"))
                        .accessibilityLabel(T("Play on screen", "在屏幕上试播"))
                    }
                }
            HStack(spacing: 7) {
                Text(effect.meta.displayName)
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Studio.ink)
                    .lineLimit(1)
                Text(effect.origin == .user ? T("Custom", "自定义")
                     : target == .open ? T("Opening", "登场") : T("Closing", "退场"))
                    .font(.system(size: 11.5)).foregroundStyle(Studio.muted).fixedSize()
                Spacer(minLength: 0)
                if !effect.meta.parameters.isEmpty {
                    Button { showParameters = true } label: {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(settings.effectParameters[effect.id] == nil ? Studio.muted : Studio.accent)
                    }
                    .buttonStyle(.plain)
                    .help(T("Adjust parameters", "调整特效参数"))
                    .accessibilityLabel(T("Adjust parameters", "调整特效参数"))
                    .disabled(!effect.isSelectable)
                    .popover(isPresented: $showParameters) { EffectParameterPanel(effect: effect, event: target) }
                }
                Menu { actions } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Studio.muted).frame(width: 20, height: 18)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(T("Assign, shuffle or edit", "指定动作、随机池与编辑"))
                .accessibilityLabel(T("More options", "更多操作"))
            }
            .help(hint)
        }
        .contentShape(Rectangle())
        .onHover { h in
            hovering = h
            if h { replay += 1 }
        }
        .confirmationDialog(
            T("Move “\(effect.meta.displayName)” to Trash?", "将「\(effect.meta.displayName)」移到废纸篓？"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(T("Move to Trash", "移到废纸篓"), role: .destructive) {
                try? FileManager.default.trashItem(at: effect.url, resultingItemURL: nil)
                EffectLibrary.shared.rescan()
            }
            Button(T("Cancel", "取消"), role: .cancel) {}
        }
    }

    @ViewBuilder private var artwork: some View {
        if let error = effect.error {
            Color.red.opacity(0.06).overlay {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(error).font(.system(size: 10, design: .monospaced)).foregroundStyle(.red)
                        if effect.stoppedByGuard {
                            Button(T("Turn Back On", "重新启用")) { EffectLibrary.shared.reenable(effect) }
                                .controlSize(.small)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10).padding(.trailing, 26)
                }
            }
        } else {
            // Covers are shared prints. Only a hovered card requests Metal work.
            Button {
                if let target { assign(target, returnToOverview: true) }
            } label: {
                StudioPrint(image: cover).overlay {
                    if hovering && !showParameters {
                        EffectThumbnail(effect: effect, replay: replay, event: target)
                            .allowsHitTesting(false)
                    }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(target == nil || !effect.isSelectable)
            .help(hint)
            .accessibilityLabel(effect.meta.displayName)
            .accessibilityHint(hint)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    @ViewBuilder private var actions: some View {
        if effect.isSelectable {
            Section(T("Use for", "应用到")) {
                ForEach(WindowEvent.allCases.filter(effect.meta.events.contains)) { event in
                    Button { assign(event, returnToOverview: false) } label: {
                        Label(event.title, systemImage: settings.assignment(for: event) == .effect(effect.id)
                              ? "checkmark" : event.symbol)
                    }
                }
            }
            Divider()
        }
        Toggle(T("Include in Shuffle", "加入随机池"), isOn: inShuffle)
        Divider()
        Button { openEditor() } label: {
            Label(effect.origin == .user ? T("Edit shader", "编辑着色器") : T("Copy to Custom & Edit", "复制为自定义并编辑"),
                  systemImage: "curlybraces")
        }
        Button { duplicateCopy() } label: { Label(T("Duplicate as Custom", "复制为新特效"), systemImage: "plus.square.on.square") }
        Button { exportShader() } label: { Label(T("Export .metal…", "导出 .metal…"), systemImage: "square.and.arrow.up") }
        Button { NSWorkspace.shared.open(effect.url) } label: { Label(T("Open in External Editor", "用外部编辑器打开"), systemImage: "arrow.up.forward.square") }
        Button { NSWorkspace.shared.activateFileViewerSelecting([effect.url]) } label: { Label(T("Show in Finder", "在访达中显示"), systemImage: "folder") }
        if effect.origin == .user {
            Divider()
            Button(role: .destructive) { confirmDelete = true } label: { Label(T("Move to Trash…", "移到废纸篓…"), systemImage: "trash") }
        }
    }

    private func openEditor() {
        if effect.origin != .user {
            guard EffectLibrary.shared.duplicateToUserFolder(effect) != nil,
                  let editable = EffectLibrary.shared.effect(id: effect.id),
                  editable.origin == .user else {
                StatusHUD.shared.show(symbol: "exclamationmark.triangle.fill",
                                      title: T("Could not create editable copy", "无法创建可编辑的用户副本"),
                                      tint: .orange)
                return
            }
            onEdit(editable)
            return
        }
        onEdit(effect)
    }

    private func duplicateCopy() {
        let newID = EffectLibrary.shared.uniqueUserID(base: effect.id + "-copy")
        guard EffectLibrary.shared.duplicateToUserFolder(effect, newID: newID) != nil,
              let copy = EffectLibrary.shared.effect(id: newID),
              copy.origin == .user else {
            StatusHUD.shared.show(symbol: "exclamationmark.triangle.fill",
                                  title: T("Could not duplicate shader", "复制着色器失败"),
                                  tint: .orange)
            return
        }
        onEdit(copy)
    }

    private func exportShader() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "metal") ?? .plainText]
        panel.nameFieldStringValue = "\(effect.id).metal"
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: effect.url, to: dest)
        }
    }
}

/// A cached still or a looping preview of an effect on the demo window.
struct EffectThumbnail: View {
    @ObservedObject var effect: Effect
    @ObservedObject private var settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Change it to start the loop over (e.g. on hover).
    var replay = 0
    /// The demo window's width and the x of its center, as fractions of the view's width.
    var windowWidth: CGFloat = 0.62
    var windowCenterX: CGFloat = 0.5
    var transparent = false
    var animate = true
    var parameterPreview: SIMD4<Float>?
    var event: WindowEvent?
    /// Explicit positions are rendered on demand. They never enter the still cache.
    var progress: Double?
    var artwork: StylePreset?

    @State private var inViewport = false

    var body: some View {
        // A lazy grid may prebuild several off-screen rows. Only create an
        // AppKit surface when the card actually reaches the scroll viewport.
        let target = event ?? WindowEvent.allCases.first(where: effect.meta.events.contains) ?? .close
        Color.clear.overlay {
            if inViewport || ThumbnailView.stillFrames {
                Surface(effect: effect, replay: replay, width: windowWidth, centerX: windowCenterX,
                        transparent: transparent, animate: animate && !reduceMotion && progress == nil,
                        speed: settings.speed(for: target),
                        params: parameterPreview ?? EffectParameters.values(for: effect, settings: settings),
                        event: target, progress: progress, artwork: artwork,
                        lightweight: progress != nil && target != .open && settings.lightweightEffects)
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return true }
            return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { inViewport = $0 }
    }

    private struct Surface: NSViewRepresentable {
        @ObservedObject var effect: Effect
        let replay: Int
        let width: CGFloat
        let centerX: CGFloat
        let transparent: Bool
        let animate: Bool
        let speed: Double
        let params: SIMD4<Float>
        let event: WindowEvent
        let progress: Double?
        let artwork: StylePreset?
        let lightweight: Bool

        func makeNSView(context: Context) -> ThumbnailView { ThumbnailView() }

        func updateNSView(_ v: ThumbnailView, context: Context) {
            v.configure(effect: effect, replay: replay, width: width, centerX: centerX,
                        transparent: transparent, animate: animate, speed: speed, params: params, event: event,
                        progress: progress, artwork: artwork, lightweight: lightweight)
        }

        static func dismantleNSView(_ v: ThumbnailView, coordinator: ()) { v.detach() }
    }
}

/// Drives all live `ThumbnailView` instances from ONE shared 30 FPS timer and ONE serial render queue.
private final class ThumbnailClock {
    static let shared = ThumbnailClock()
    let renderQueue = DispatchQueue(label: "folio.thumbnail.shared", qos: .userInitiated)

    private var views = NSHashTable<ThumbnailView>.weakObjects()
    private var timer: Timer?

    func register(_ view: ThumbnailView) {
        views.add(view)
        startIfNeeded()
    }

    func unregister(_ view: ThumbnailView) {
        views.remove(view)
        stopIfIdle()
    }

    private func startIfNeeded() {
        guard timer == nil, views.count > 0 else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.step() }
        t.tolerance = 0.006
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopIfIdle() {
        if views.allObjects.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func step() {
        let all = views.allObjects
        if all.isEmpty { stopIfIdle(); return }
        let now = CACurrentMediaTime()
        for v in all { v.step(now: now) }
    }
}

/// Static cards keep only an ordinary image layer. A live preview owns a drawable
/// and participates in the shared clock only while its window is visible.
final class ThumbnailView: NSView {
    /// `--snapshot-ui` captures the view synchronously, including off-screen windows.
    static var stillFrames = false
    private static let stills = ThumbnailCache<NSString, CGImage>()
    private static var cacheGeneration: UInt64 = 0
    private static var artworkScale: CGFloat = 0
    private static var demoBytes = 0
    private static var sheet: CGImage?

    /// A late readback may still display on an active view. It must never
    /// repopulate the caches after a pressure notification or manual purge.
    static func releaseCaches() {
        cacheGeneration &+= 1
        stills.trim(to: 0)
        demo.removeAll()
        demoBytes = 0
        sheet = nil
        ResourceBudget.shared.report(.thumbnail, bytes: 0)
    }

    private static func account(for limit: Int) {
        stills.trim(to: limit - demoBytes)
        ResourceBudget.shared.report(.thumbnail, bytes: demoBytes + stills.bytes)
    }

    private var displayedEffect: Effect?
    private func bind(_ next: Effect?) {
        guard displayedEffect !== next else { return }
        displayedEffect?.hide(from: self)
        displayedEffect = next
        next?.display(in: self)
    }

    func detach() {
        effect = nil
        refresh()
    }

    private var effect: Effect?
    private var previewEvent: WindowEvent = .close
    private var revision = -1
    private var replay = 0
    private var windowWidth: CGFloat = 0.62
    private var windowCenterX: CGFloat = 0.5
    private let stillLayer = CALayer()
    private var metalLayer: CAMetalLayer?
    private let windowLayer = CALayer()
    private let backdrop = CAGradientLayer()
    private var texture: MTLTexture?
    private var start = CACurrentMediaTime()
    private var stillKey: NSString?
    private var pendingStill: DispatchWorkItem?
    private var budgetRetry: DispatchWorkItem?
    private var renderedPauseFrame = false
    private var animate = true
    private var progress: Double?
    private var artwork: StylePreset?
    private var lightweight = false
    private var waitingForFrame = false
    private(set) var clockRunning = false
    private var speed: Double = 1
    private var params = SIMD4<Float>.zero

    private func playbackDuration(of effect: Effect) -> Double {
        effect.meta.playbackDuration(speed: speed)
    }

    func configure(effect: Effect, replay: Int, width: CGFloat, centerX: CGFloat,
                   transparent: Bool, animate: Bool, speed: Double, params: SIMD4<Float>? = nil,
                   event: WindowEvent? = nil, progress: Double? = nil, artwork: StylePreset? = nil,
                   lightweight: Bool = false) {
        let progress = progress.map(PreviewPosition.clamped)
        let parameters = params ?? EffectParameters.values(for: effect)
        backdrop.isHidden = transparent
        let revision = effect.isReady ? effect.revision : -1
        let event = event ?? WindowEvent.allCases.first(where: effect.meta.events.contains) ?? .close
        let changed = self.effect !== effect || self.revision != revision || previewEvent != event || self.artwork != artwork
        guard changed || replay != self.replay || animate != self.animate || speed != self.speed
                || self.progress != progress || self.lightweight != lightweight
                || width != windowWidth || centerX != windowCenterX || parameters != self.params else { return }
        self.params = parameters
        self.progress = progress
        self.artwork = artwork
        self.lightweight = lightweight
        if changed {
            self.effect = effect
            self.revision = revision
            previewEvent = event
            texture = nil
            windowLayer.contents = nil
            backdrop.colors = previewEvent == .open
                ? [CGColor(red: 0.28, green: 0.33, blue: 0.50, alpha: 1), CGColor(red: 0.15, green: 0.17, blue: 0.30, alpha: 1)]
                : [CGColor(red: 0.20, green: 0.38, blue: 0.34, alpha: 1), CGColor(red: 0.06, green: 0.19, blue: 0.20, alpha: 1)]
            cancelStill()
            stopAnimating()
        }
        self.replay = replay
        windowWidth = width
        windowCenterX = centerX
        self.speed = speed
        self.animate = animate
        start = CACurrentMediaTime()
        renderedPauseFrame = false
        refresh()
    }

    private var rendering = false
    private static var demo: [StylePreset: (image: CGImage, texture: MTLTexture)] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        backdrop.startPoint = CGPoint(x: 0, y: 1)
        backdrop.endPoint = CGPoint(x: 1, y: 0)
        layer?.addSublayer(backdrop)
        layer?.addSublayer(windowLayer)
        windowLayer.contentsGravity = .resize

        layer?.addSublayer(stillLayer)
    }

    private func useDemoWindow(for effect: Effect, budget: ThumbnailBudget) {
        let style = artwork ?? StudioArtwork.style(for: effect.id)
        if Self.sheet == nil, let sheet = StudioArtwork.coverSheet(maxSize: Int(1440 * budget.artworkScale)) {
            Self.sheet = sheet
            Self.demoBytes += sheet.bytesPerRow * sheet.height
            Self.account(for: budget.limit)
        }
        // The overview and parameter editor both reuse the same crane. Draw
        // that one family at higher resolution when the shared budget permits.
        let demoScale = budget.demoScale(for: style)
        if Self.demo[style] == nil,
           let image = StudioArtwork.window(for: style, scale: demoScale,
                                           sheet: demoScale == budget.artworkScale ? Self.sheet : nil) ?? Images.demoWindow(),
           let texture = Renderer.shared.makeTexture(from: image) {
            let bytes = image.bytesPerRow * image.height + texture.allocatedSize
            guard Self.demoBytes + bytes <= budget.limit else { return }
            Self.demo[style] = (image, texture)
            Self.demoBytes += bytes
            Self.account(for: budget.limit)
        }
        texture = Self.demo[style]?.texture
        windowLayer.contents = Self.demo[style]?.image
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        pendingStill?.cancel()
        budgetRetry?.cancel()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var windowRect: CGRect {
        let aspect: CGFloat = 720.0 / 460.0
        var w = bounds.width * windowWidth
        var h = w / aspect
        let maxH = bounds.height * 0.72
        if h > maxH {
            h = maxH
            w = h * aspect
        }
        return CGRect(x: bounds.width * windowCenterX - w / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.removeObserver(self, name: .folioPerformanceDidChange, object: nil)
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(budgetChanged),
                               name: .folioPerformanceDidChange, object: nil)
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(scrolled),
                                   name: NSView.boundsDidChangeNotification, object: clip)
            }
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        refresh()
    }

    override func viewDidHide() {
        super.viewDidHide()
        refresh()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refresh()
    }

    @objc private func visibilityChanged(_ notification: Notification) { refresh() }

    @objc private func scrolled(_ notification: Notification) {
        if visible && inViewport != (displayedEffect != nil) { refresh() }
    }

    @objc private func budgetChanged(_ notification: Notification) {
        texture = nil
        windowLayer.contents = nil
        refresh()
    }

    private var visible: Bool {
        window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
    }

    /// NSView.visibleRect may still cover the whole card inside an NSClipView.
    var inViewport: Bool {
        guard !visibleRect.isEmpty else { return false }
        guard let clip = enclosingScrollView?.contentView else { return true }
        return !bounds.intersection(convert(clip.bounds, from: clip)).isEmpty
    }

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        backdrop.frame = bounds
        stillLayer.frame = bounds
        windowLayer.frame = windowRect

        guard let window, let effect, !bounds.isEmpty,
              Self.stillFrames || (visible && inViewport) else {
            bind(nil)
            budgetRetry?.cancel()
            budgetRetry = nil
            stopAnimating()
            cancelStill()
            texture = nil
            windowLayer.contents = nil
            return
        }
        bind(effect)
        guard let pipeline = effect.pipeline else { return }
        let available = ResourceBudget.shared.available(.thumbnail)
        guard let budget = ThumbnailBudget(bytes: available) else {
            if Self.demoBytes > 0 || Self.stills.bytes > 0 { Self.releaseCaches() }
            // A foreground animation can temporarily use the entire shared
            // budget. No mode change is posted when it returns those buffers.
            if budgetRetry == nil, !Self.stillFrames {
                let retry = DispatchWorkItem { [weak self] in
                    self?.budgetRetry = nil
                    self?.refresh()
                }
                budgetRetry = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: retry)
            }
            stopAnimating()
            cancelStill()
            texture = nil
            windowLayer.contents = nil
            return
        }
        budgetRetry?.cancel()
        budgetRetry = nil
        if Self.artworkScale != budget.artworkScale || Self.demoBytes > budget.limit {
            Self.releaseCaches()
            Self.artworkScale = budget.artworkScale
            texture = nil
        }
        if texture == nil { useDemoWindow(for: effect, budget: budget) }
        guard texture != nil else { return }
        Self.account(for: budget.limit)
        let scale = window.backingScaleFactor
        let live = (animate || progress != nil) && !Self.stillFrames
        let size = budget.size(for: bounds.size, scale: scale, animated: live)
        if progress == 0 && previewEvent != .open {
            // At the start of a particle-only exit, the real window is still visible.
            cancelStill()
            stopAnimating()
            windowLayer.isHidden = false
        } else if live {
            cancelStill()
            startAnimating(scale: scale, size: size)
            if progress != nil {
                if rendering { waitingForFrame = true }
                else { step(now: CACurrentMediaTime()) }
            }
        } else {
            stopAnimating()
            drawStill(effect, pipeline: pipeline, size: size)
        }
    }

    private func cancelStill() {
        guard stillKey != nil else { return }
        pendingStill?.cancel()
        pendingStill = nil
        stillKey = nil
        stillLayer.contents = nil
        windowLayer.isHidden = false
    }

    static func stillCacheKey(_ effect: Effect, uniforms u: ExitUniforms) -> NSString {
        // A custom replacement can reuse a built-in ID and revision. The monitor
        // also changes if a prelude reload replaces an otherwise identical effect.
        let shader = "\(effect.id)#\(effect.revision)#\(effect.sourceHash ?? "")#\(ObjectIdentifier(effect.monitor))"
        return "\(shader)#\(u.size)#\(u.win)#\(u.duration)#\(u.accent)#\(u.event)#\(u.params)#\(u.hasSnapshot)#\(u.progress)" as NSString
    }

    private func drawStill(_ effect: Effect, pipeline: MTLRenderPipelineState, size: CGSize) {
        let u = uniforms(at: playbackDuration(of: effect) * (progress ?? 0.45), of: effect, size: size)
        let key = "\(Self.stillCacheKey(effect, uniforms: u))#\(artwork?.rawValue ?? "")" as NSString
        guard key != stillKey else { return }
        pendingStill?.cancel()
        pendingStill = nil
        stillKey = key
        let generation = Self.cacheGeneration
        if progress == nil, let image = Self.stills.value(for: key) {
            displayStill(image)
            return
        }

        // Snapshot all mutable effect state on main. Only GPU work and readback run on the queue.
        let monitor = effect.monitor
        let render = { [texture] () -> CGImage? in
            guard let off = OffscreenRenderer(width: Int(size.width), height: Int(size.height)),
                  let image = off.render(pipeline, uniforms: u, texture: texture, watch: monitor.watch) else { return nil }
            return image
        }
        if Self.stillFrames {
            displayStill(render())
            return
        }
        let work = DispatchWorkItem { [weak self] in
            let image = render()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stillKey == key, self.effect?.isReady == true,
                      self.effect?.monitor === monitor else { return }
                self.pendingStill = nil
                if let image, generation == Self.cacheGeneration {
                    let limit = ResourceBudget.shared.available(.thumbnail)
                    if Self.demoBytes > limit {
                        Self.releaseCaches()
                    } else {
                        Self.stills.insert(image, for: key, cost: image.height * image.bytesPerRow,
                                           limit: limit - Self.demoBytes)
                        Self.account(for: limit)
                    }
                }
                self.displayStill(image)
            }
        }
        pendingStill = work
        ThumbnailClock.shared.renderQueue.async(execute: work)
    }

    private func displayStill(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stillLayer.contents = image
        windowLayer.isHidden = image != nil && previewEvent != .open
        CATransaction.commit()
        if image == nil { stillKey = nil }
    }

    private func startAnimating(scale: CGFloat, size: CGSize) {
        let metal = metalLayer ?? CAMetalLayer()
        if metalLayer == nil {
            metal.device = Renderer.shared.device
            metal.pixelFormat = .bgra8Unorm
            metal.framebufferOnly = true
            metal.isOpaque = false
            metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer?.addSublayer(metal)
            metalLayer = metal
            renderedPauseFrame = false
            start = CACurrentMediaTime()
        }
        if progress == nil && !clockRunning {
            ThumbnailClock.shared.register(self)
            clockRunning = true
        } else if progress != nil && clockRunning {
            ThumbnailClock.shared.unregister(self)
            clockRunning = false
        }
        metal.frame = bounds
        metal.contentsScale = scale
        if metal.drawableSize != size {
            metal.drawableSize = size
            renderedPauseFrame = false
        }
    }

    private func stopAnimating() {
        waitingForFrame = false
        guard let metalLayer else { return }
        if clockRunning { ThumbnailClock.shared.unregister(self); clockRunning = false }
        metalLayer.removeFromSuperlayer()
        self.metalLayer = nil
        windowLayer.isHidden = false
    }

    fileprivate func step(now: CFTimeInterval) {
        guard !rendering, let metalLayer else { return }
        guard visible, inViewport, let effect, let pipeline = effect.pipeline else {
            refresh()
            return
        }
        let duration = playbackDuration(of: effect)
        let t = progress.map { $0 * duration } ?? (now - start).truncatingRemainder(dividingBy: duration + 0.9)
        let inPauseGap = progress == nil && t >= duration
        // Submit the rest frame once between loops.
        if inPauseGap && renderedPauseFrame { return }

        let isOpen = previewEvent == .open
        let u = uniforms(at: t, of: effect, size: metalLayer.drawableSize)
        let monitor = effect.monitor
        rendering = true
        ThumbnailClock.shared.renderQueue.async { [weak self, texture] in
            var committed = false
            if let drawable = metalLayer.nextDrawable(), let cb = Renderer.shared.queue.makeCommandBuffer() {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.texture
                if Renderer.shared.encode(pipeline, uniforms: u, texture: texture, pass: pass, commandBuffer: cb) {
                    monitor.watch(cb)
                    cb.present(drawable)
                    cb.commit()
                    committed = true
                }
            }
            DispatchQueue.main.async { [weak self, committed] in
                guard let self else { return }
                self.rendering = false
                // Coalesce fast scrubbing into a single latest-position redraw.
                if self.waitingForFrame {
                    self.waitingForFrame = false
                    if self.progress != nil { self.step(now: CACurrentMediaTime()) }
                }
                guard self.metalLayer === metalLayer, committed else { return }
                self.renderedPauseFrame = inPauseGap
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.windowLayer.isHidden = !isOpen && !inPauseGap
                CATransaction.commit()
            }
        }
    }

    private func uniforms(at t: Double, of effect: Effect, size: CGSize) -> ExitUniforms {
        let isOpen = previewEvent == .open
        let duration = playbackDuration(of: effect)
        let finished = isOpen || lightweight || effect.exitStyle == .particles
        let position = progress ?? (t < duration ? min(t / duration, 1) : (finished ? 1 : 0))
        let px = size.width / max(bounds.width, 1)
        let r = windowRect
        var u = ExitUniforms()
        u.size = SIMD2(Float(size.width), Float(size.height))
        u.win = SIMD4(Float(r.minX * px), Float((bounds.height - r.maxY) * px), Float(r.width * px), Float(r.height * px))
        u.cursor = SIMD2(u.win.x + u.win.z * 0.04, u.win.y + u.win.w * 0.05)
        u.progress = Float(position)
        u.time = Float(min(t, duration))
        u.duration = Float(duration)
        u.seed = 0.37
        u.scale = Float(r.width * px / 720)
        u.event = Int32(previewEvent.rawValue)
        u.params = params
        u.corner = Float(Images.demoCorner) * u.scale
        if let a = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            u.accent = SIMD4(Float(a.redComponent), Float(a.greenComponent), Float(a.blueComponent), 1)
        }
        if lightweight && !isOpen { u.useLightweightExit(for: effect) }
        return u
    }
}
