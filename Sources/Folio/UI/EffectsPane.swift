import AppKit
import Metal
import SwiftUI
import UniformTypeIdentifiers

private enum EffectFilter: String, CaseIterable, Identifiable {
    case all, exit, open, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: T("All", "全部")
        case .exit: T("Closing", "退场")
        case .open: T("Opening", "登场")
        case .custom: T("Custom", "自定义")
        }
    }
}

struct EffectsPane: View {
    @ObservedObject var library = EffectLibrary.shared
    @ObservedObject var settings = Settings.shared

    @State private var search = ""
    @State private var filter: EffectFilter = .all
    @State private var editingEffect: Effect?
    @State private var isDropTargeted = false

    private let columns = [GridItem(.adaptive(minimum: 204, maximum: 300), spacing: 15)]

    private var filteredEffects: [Effect] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return library.effects.filter { e in
            switch filter {
            case .all: break
            case .exit: if e.meta.events == [.open] { return false }
            case .open: if !e.meta.events.contains(.open) { return false }
            case .custom: if e.origin == .builtIn { return false }
            }
            guard !q.isEmpty else { return true }
            let hay = [e.id, e.meta.name, e.meta.nameZh ?? "", e.meta.description ?? "",
                       e.meta.descriptionZh ?? "", e.meta.author ?? ""]
                .joined(separator: " ").lowercased()
            return hay.contains(q)
        }
    }

    private var exitCount: Int { library.effects.filter { $0.meta.events != [.open] }.count }
    private var openCount: Int { library.effects.filter { $0.meta.events.contains(.open) }.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                toolbar
                if filteredEffects.isEmpty {
                    emptyState
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(filteredEffects) { effect in
                            EffectCard(effect: effect) { target in
                                editingEffect = target
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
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
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(item: $editingEffect) { effect in
            ShaderEditorSheet(effect: effect)
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(T("Search effects…", "搜索特效…"), text: $search)
                        .textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
                .frame(minWidth: 180, maxWidth: 260)

                Spacer()

                Button { createNewEffect() } label: {
                    Label(T("New Shader", "新建着色器"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()

                Button { importEffect() } label: {
                    Label(T("Import…", "导入…"), systemImage: "square.and.arrow.down")
                }
                .fixedSize()

                Menu {
                    Button {
                        settings.shuffleExcluded.removeAll()
                    } label: { Label(T("Include All in Shuffle", "全部加入随机池"), systemImage: "checkmark.circle") }
                    Button {
                        settings.shuffleExcluded = Set(library.effects.map(\.id))
                    } label: { Label(T("Clear Shuffle Pool", "清空随机池"), systemImage: "minus.circle") }
                    Divider()
                    Button { NSWorkspace.shared.open(Paths.userEffects) } label: {
                        Label(T("Open Custom Effects Folder", "打开自定义特效文件夹"), systemImage: "folder")
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(T("More options", "更多操作"))
            }

            HStack(spacing: 12) {
                Picker("", selection: $filter) {
                    ForEach(EffectFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                Text(T("\(filteredEffects.count) shown · \(exitCount) closing · \(openCount) opening · drop .metal to import",
                       "显示 \(filteredEffects.count) 个 · \(exitCount) 退场 · \(openCount) 登场 · 支持拖入 .metal"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
            Text(filter == .custom && search.isEmpty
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
        if let created = library.effect(id: id) {
            library.compile(created)
            editingEffect = created
        }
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
    var onEdit: (Effect) -> Void

    @State private var hovering = false
    @State private var replay = 0
    @State private var confirmDelete = false

    private var inShuffle: Binding<Bool> {
        Binding(get: { !settings.shuffleExcluded.contains(effect.id) },
                set: { on in
                    if on { settings.shuffleExcluded.remove(effect.id) } else { settings.shuffleExcluded.insert(effect.id) }
                })
    }

    private var assignedEvents: [WindowEvent] {
        WindowEvent.allCases.filter { settings.assignment(for: $0) == .effect(effect.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let error = effect.error {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(error).font(.system(size: 10, design: .monospaced)).foregroundStyle(.red)
                            if effect.stoppedByGuard {
                                Button(T("Turn Back On", "重新启用")) { EffectLibrary.shared.reenable(effect) }
                                    .controlSize(.small)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                    .background(Color.red.opacity(0.06))
                } else {
                    EffectThumbnail(effect: effect, replay: replay)
                }
            }
            .frame(height: 132)
            .clipped()
            .overlay(alignment: .topLeading) {
                HStack(spacing: 5) {
                    if effect.origin == .user {
                        Text(T("Custom", "自定义"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(Color.accentColor.opacity(0.9)))
                    }
                    if let first = assignedEvents.first {
                        Label(first.title, systemImage: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(Color.green.opacity(0.85)))
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                Text(String(format: "%.2fs", effect.meta.duration))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                    .background(Capsule().fill(.black.opacity(0.42)))
                    .padding(8)
            }
            .overlay(alignment: .bottomTrailing) {
                if hovering && effect.isReady {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 24)).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.48))
                        .padding(8)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { ExitEngine.shared.preview(effect) }
            .help(T("Click to play on screen", "点击在屏幕上试播"))

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(effect.meta.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    ForEach(effect.meta.events.sorted { $0.rawValue < $1.rawValue }) { e in
                        Image(systemName: e.symbol)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help(e.title)
                    }
                }

                Text(effect.meta.displayDescription ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)

                HStack(spacing: 8) {
                    Toggle(T("Shuffle", "随机"), isOn: inShuffle)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Spacer()
                    Button { ExitEngine.shared.preview(effect) } label: { Image(systemName: "play.fill") }
                        .help(T("Play on screen", "在屏幕上播放")).disabled(!effect.isReady)
                    Button { openEditor() } label: { Image(systemName: "curlybraces") }
                        .help(effect.origin == .user ? T("Open in Shader Studio", "在着色器工作室中编辑")
                              : T("Copy to Custom & Edit", "复制为自定义并编辑"))
                    Menu {
                        if effect.isReady {
                            Section(T("Use For Event", "设为场景默认")) {
                                ForEach(effect.meta.events.sorted { $0.rawValue < $1.rawValue }) { ev in
                                    Button {
                                        settings.assignments[ev] = .effect(effect.id)
                                    } label: {
                                        Label(ev.title, systemImage: settings.assignment(for: ev) == .effect(effect.id) ? "checkmark" : ev.symbol)
                                    }
                                }
                            }
                            Divider()
                        }
                        Button { duplicateCopy() } label: { Label(T("Duplicate as Custom", "复制为新特效"), systemImage: "plus.square.on.square") }
                        Button { exportShader() } label: { Label(T("Export .metal…", "导出 .metal…"), systemImage: "square.and.arrow.up") }
                        Button { NSWorkspace.shared.open(effect.url) } label: { Label(T("Open in External Editor", "用外部编辑器打开"), systemImage: "arrow.up.forward.square") }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([effect.url]) } label: { Label(T("Show in Finder", "在访达中显示"), systemImage: "folder") }
                        if effect.origin == .user {
                            Divider()
                            Button(role: .destructive) { confirmDelete = true } label: { Label(T("Move to Trash…", "移到废纸篓…"), systemImage: "trash") }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .buttonStyle(.borderless)
                .padding(.top, 2)
            }
            .padding(11)
        }
        .background(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous).fill(.background.secondary))
        .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                .strokeBorder(hovering ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .onHover { h in
            withAnimation(.easeOut(duration: 0.14)) { hovering = h }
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

/// A looping live preview of an effect on the demo window.
struct EffectThumbnail: NSViewRepresentable {
    @ObservedObject var effect: Effect
    /// Change it to start the loop over (e.g. on hover).
    var replay = 0
    /// The demo window's width and the x of its center, as fractions of the view's width.
    var windowWidth: CGFloat = 0.62
    var windowCenterX: CGFloat = 0.5

    private var restartKey: String { "\(effect.id)#\(effect.revision)#\(replay)" }

    func makeNSView(context: Context) -> ThumbnailView {
        let v = ThumbnailView()
        v.effect = effect
        v.restartKey = restartKey
        v.place(width: windowWidth, centerX: windowCenterX)
        return v
    }

    func updateNSView(_ v: ThumbnailView, context: Context) {
        v.place(width: windowWidth, centerX: windowCenterX)
        guard v.effect !== effect || v.restartKey != restartKey else { return }
        v.effect = effect
        v.restartKey = restartKey
        v.restart()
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
        if views.count == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func step() {
        let all = views.allObjects
        if all.isEmpty { stopIfIdle(); return }
        let now = CACurrentMediaTime()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for v in all {
            v.step(now: now, reduceMotion: reduceMotion)
        }
    }
}

/// Draws one looping thumbnail driven by `ThumbnailClock.shared`.
final class ThumbnailView: NSView {
    /// `--snapshot-ui`: draw one still frame into an ordinary layer, which a view snapshot can capture.
    static var stillFrames = false

    var effect: Effect? {
        didSet {
            renderedStatic = false
            renderedPauseFrame = false
            if Self.stillFrames { needsLayout = true }
        }
    }
    var restartKey = ""
    private var windowWidth: CGFloat = 0.62
    private var windowCenterX: CGFloat = 0.5
    private let stillLayer = CALayer()
    private let metalLayer = CAMetalLayer()
    private let windowLayer = CALayer()
    private let backdrop = CAGradientLayer()
    private var texture: MTLTexture?
    private var start = CACurrentMediaTime()
    private var renderedStatic = false
    private var renderedStaticRevision = -1
    private var renderedPauseFrame = false
    private var rendering = false
    private static var demo: [Bool: (image: CGImage, texture: MTLTexture)] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        backdrop.colors = [CGColor(red: 0.08, green: 0.25, blue: 0.24, alpha: 1), CGColor(red: 0.13, green: 0.19, blue: 0.24, alpha: 1)]
        backdrop.startPoint = CGPoint(x: 0, y: 1)
        backdrop.endPoint = CGPoint(x: 1, y: 0)
        layer?.addSublayer(backdrop)
        layer?.addSublayer(windowLayer)
        windowLayer.contentsGravity = .resize

        metalLayer.device = Renderer.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer?.addSublayer(metalLayer)
        if Self.stillFrames { layer?.addSublayer(stillLayer) }

        useDemoWindow()
    }

    private func useDemoWindow() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if Self.demo[dark] == nil {
            let accent = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            if let img = Images.demoWindow(size: CGSize(width: 720, height: 460), scale: 2, dark: dark, accent: accent),
               let tex = Renderer.shared.makeTexture(from: img) {
                Self.demo[dark] = (img, tex)
            }
        }
        texture = Self.demo[dark]?.texture
        windowLayer.contents = Self.demo[dark]?.image
        renderedStatic = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        useDemoWindow()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { ThumbnailClock.shared.unregister(self) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func restart() {
        start = CACurrentMediaTime()
        renderedStatic = false
        renderedPauseFrame = false
    }

    func place(width: CGFloat, centerX: CGFloat) {
        guard width != windowWidth || centerX != windowCenterX else { return }
        windowWidth = width
        windowCenterX = centerX
        renderedStatic = false
        needsLayout = true
    }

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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.frame = bounds
        metalLayer.frame = bounds
        stillLayer.frame = bounds
        windowLayer.frame = windowRect
        CATransaction.commit()
        updateDrawableSize()
        renderedStatic = false
        renderedPauseFrame = false
        if Self.stillFrames { drawStill() }
    }

    private func drawStill() {
        let scale = window?.backingScaleFactor ?? 2
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard let effect, let pipeline = effect.pipeline, size.width > 0, size.height > 0,
              let off = OffscreenRenderer(width: Int(size.width), height: Int(size.height)) else { return }
        let isOpen = effect.meta.events == [.open]
        stillLayer.contents = off.render(pipeline, uniforms: uniforms(at: effect.meta.duration * 0.45, of: effect, size: size),
                                         texture: texture)
        windowLayer.isHidden = !isOpen
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2
        let target = CGSize(width: max((bounds.width * scale).rounded(), 1), height: max((bounds.height * scale).rounded(), 1))
        metalLayer.contentsScale = scale
        if metalLayer.drawableSize != target { metalLayer.drawableSize = target }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && !Self.stillFrames {
            updateDrawableSize()
            ThumbnailClock.shared.register(self)
        } else {
            ThumbnailClock.shared.unregister(self)
        }
    }

    fileprivate func step(now: CFTimeInterval, reduceMotion: Bool) {
        guard !Self.stillFrames, !rendering,
              let window, window.occlusionState.contains(.visible),
              !visibleRect.isEmpty, !isHiddenOrHasHiddenAncestor,
              let effect, let pipeline = effect.pipeline else { return }
        if reduceMotion && renderedStatic && renderedStaticRevision == effect.revision { return }

        let isOpen = effect.meta.events == [.open]
        let duration = effect.meta.duration
        let t: Double
        let inPauseGap: Bool
        if reduceMotion {
            t = duration * 0.45
            inPauseGap = false
        } else {
            let cycle = duration + 0.9
            t = (now - start).truncatingRemainder(dividingBy: cycle)
            inPauseGap = t >= duration
        }

        // During the 0.9s rest gap between loops, submit the rest frame once instead of 30×/sec.
        if inPauseGap && renderedPauseFrame { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        windowLayer.isHidden = !isOpen && t < duration
        CATransaction.commit()

        let size = metalLayer.drawableSize
        guard size.width >= 1, size.height >= 1 else { return }
        let u = uniforms(at: t, of: effect, size: size)
        rendering = true
        let layer = metalLayer, texture = texture, uniforms = u
        let rev = effect.revision
        let markStatic = reduceMotion
        let markPause = inPauseGap
        ThumbnailClock.shared.renderQueue.async { [weak self] in
            var committed = false
            if let drawable = layer.nextDrawable(), let cb = Renderer.shared.queue.makeCommandBuffer() {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.texture
                Renderer.shared.encode(pipeline, uniforms: uniforms, texture: texture, pass: pass, commandBuffer: cb)
                EffectGuard.watch(cb, effect: effect)
                cb.present(drawable)
                cb.commit()
                committed = true
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.rendering = false
                if committed {
                    if markStatic && self.effect?.revision == rev {
                        self.renderedStatic = true
                        self.renderedStaticRevision = rev
                    }
                    self.renderedPauseFrame = markPause
                }
            }
        }
    }

    private func uniforms(at t: Double, of effect: Effect, size: CGSize) -> ExitUniforms {
        let isOpen = effect.meta.events == [.open]
        let duration = effect.meta.duration
        let progress = min(t / duration, 1)
        let px = size.width / max(bounds.width, 1)
        let r = windowRect
        var u = ExitUniforms()
        u.size = SIMD2(Float(size.width), Float(size.height))
        u.win = SIMD4(Float(r.minX * px), Float((bounds.height - r.maxY) * px), Float(r.width * px), Float(r.height * px))
        u.cursor = SIMD2(u.win.x + u.win.z * 0.04, u.win.y + u.win.w * 0.05)
        u.progress = Float(t < duration ? progress : (isOpen ? 1 : 0))
        u.time = Float(min(t, duration))
        u.duration = Float(duration)
        u.seed = 0.37
        u.scale = Float(r.width * px / 720)
        u.event = Int32(isOpen ? WindowEvent.open.rawValue : WindowEvent.close.rawValue)
        u.corner = Float(Images.demoCorner) * u.scale
        if let a = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            u.accent = SIMD4(Float(a.redComponent), Float(a.greenComponent), Float(a.blueComponent), 1)
        }
        if t >= duration && !isOpen {
            u.progress = 0
        }
        return u
    }
}
