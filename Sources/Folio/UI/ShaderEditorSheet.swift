import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Built-in live Metal Shader Studio with real-time compilation, GPU frame-time meter,
/// validation checks, export, and a collapsible Metal prelude cheatsheet.
struct ShaderEditorSheet: View {
    @State private var current: Effect

    init(effect: Effect) { _current = State(initialValue: effect) }

    var body: some View {
        ShaderEditor(effect: current) { current = $0 }
            .id(ObjectIdentifier(current))
    }
}

private struct ShaderEditor: View {
    @ObservedObject var effect: Effect
    let open: (Effect) -> Void
    @ObservedObject private var library = EffectLibrary.shared
    @ObservedObject private var settings = Settings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var savedFile: ShaderFile?
    @State private var fileError: String?
    @State private var fileMissing = false
    @State private var confirmReload = false
    @State private var compileError: String?
    @State private var report: EffectValidator.Report?
    @State private var saving = false
    @State private var validating = false
    @State private var statusMessage: String?
    @State private var showCheatsheet = false
    @State private var confirmDiscard = false
    @State private var session = UUID()
    @State private var opened = false
    @State private var resolved = false
    @State private var recovered = false
    @State private var draftTask: Task<Void, Never>?
    @State private var draftWarning: String?
    @State private var previewing = false

    private var hasEdits: Bool { !code.utf8.elementsEqual((savedFile?.source ?? "").utf8) }
    private var hasUnsavedChanges: Bool { hasEdits || (fileError != nil && savedFile != nil) }
    private var canSave: Bool { savedFile != nil && fileError == nil && !busy }
    private var busy: Bool { saving || validating }
    private enum AfterSave { case done, close, preview, validate }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(16)
            Divider()
            HStack(spacing: 0) {
                CodeTextView(text: $code)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showCheatsheet {
                    Divider()
                    cheatsheetDrawer
                        .frame(width: 245)
                }
            }
            if let fileError {
                conflictBanner(fileError)
            } else if let err = compileError {
                diagnosticBanner(title: T("Compile Error", "编译错误"), lines: [err], color: .red)
            } else if let report, !report.problems.isEmpty {
                diagnosticBanner(title: T("Validation Issues", "检查发现问题"), lines: report.problems, color: .orange)
            } else if let report, report.passed {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(T("All checks passed: seamless start, clean finish, and fast GPU execution.",
                           "全部检查通过：开头无缝衔接、结尾完全透明，且 GPU 耗时达标。"))
                        .font(.callout)
                    Spacer()
                    if let ms = report.frameMs {
                        Text(String(format: "%.2f ms/frame", ms))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.green.opacity(0.08))
            }
            Divider()
            footer.padding(.horizontal, 16).padding(.vertical, 12)
        }
        .frame(minWidth: 780, idealWidth: 900, minHeight: 560, idealHeight: 650)
        .onAppear {
            if !opened {
                opened = true
                loadSource()
                restoreDraft()
            }
            ShaderEditingGuard.shared.attach(token: session, id: effect.id, check: confirmDeparture)
        }
        .onDisappear {
            ShaderEditingGuard.shared.detach(token: session)
            draftTask?.cancel()
            if !resolved && hasUnsavedChanges { persistDraft() }
        }
        .onChange(of: library.effect(id: effect.id).map(ObjectIdentifier.init)) { libraryChanged() }
        .onChange(of: effect.revision) { libraryChanged() }
        .onChange(of: effect.error) { libraryChanged() }
        .onChange(of: code) {
            report = nil
            statusMessage = nil
            if hasUnsavedChanges { compileError = nil }
            scheduleDraft()
        }
        .interactiveDismissDisabled(hasUnsavedChanges || saving)
        .confirmationDialog(
            T("You have unsaved shader changes.", "当前着色器有未保存的修改。"),
            isPresented: $confirmDiscard,
            titleVisibility: .visible
        ) {
            if fileError == nil {
                Button(T("Save & Close", "保存并关闭")) { save(then: .close) }
            } else {
                Button(T("Save a Copy", "另存副本")) { saveCopy() }
            }
            Button(T("Discard Changes", "放弃修改"), role: .destructive) {
                endSession()
                dismiss()
            }
            Button(T("Continue Editing", "继续编辑"), role: .cancel) {}
        }
        .confirmationDialog(
            T("Replace your edits with the version on disk?", "用磁盘上的版本替换当前修改？"),
            isPresented: $confirmReload, titleVisibility: .visible
        ) {
            Button(T("Reload", "重新载入"), role: .destructive) { loadSource(reloading: true) }
            Button(T("Cancel", "取消"), role: .cancel) {}
        }
    }

    private func conflictBanner(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if !fileMissing {
                Button(T("Reload", "重新载入")) {
                    if hasEdits { confirmReload = true } else { loadSource(reloading: true) }
                }
            }
            Button(T("Save a Copy", "另存副本")) { saveCopy() }
                .buttonStyle(.borderedProminent)
                .disabled(savedFile == nil && code.isEmpty)
        }
        .disabled(busy)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color.orange.opacity(0.09))
    }

    private var header: some View {
        let event = WindowEvent.allCases.first(where: effect.meta.events.contains) ?? .close
        return HStack(alignment: .center, spacing: 14) {
            EffectThumbnail(effect: effect, animate: previewing, event: event)
                .onHover { previewing = $0 }
                .frame(width: 156, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.quaternary))
                .allowsHitTesting(canSave)
                .onTapGesture { save(then: .preview) }
                .help(T("Click to save & preview on screen", "点击保存并在屏幕上试播"))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(effect.meta.displayName).font(.title3.bold()).lineLimit(1)
                    if hasUnsavedChanges {
                        StatusPill(text: T("Unsaved", "未保存"), color: .orange)
                    }
                    if let ms = report?.frameMs {
                        StatusPill(text: String(format: "%.2f ms", ms), color: ms <= 8 ? .green : .orange)
                    }
                }
                Text(effect.url.lastPathComponent)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Label(String(format: "%.2fs", effect.meta.playbackDuration(speed: settings.speed(for: event))), systemImage: "timer")
                    Label(effect.meta.padding.map { "\(Int($0)) pt" } ?? T("Full Screen", "全屏画布"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .font(.caption).foregroundStyle(.secondary)
                if saving {
                    Text(T("Compiling…", "编译中…")).font(.caption).foregroundStyle(.secondary)
                } else if let draftWarning {
                    Text(T("Draft backup failed", "草稿备份失败"))
                        .font(.caption).foregroundStyle(.orange).help(draftWarning)
                } else if recovered {
                    Text(T("Recovered a local draft.", "已恢复本机草稿。"))
                        .font(.caption).foregroundStyle(Studio.accent)
                } else if let statusMessage {
                    Text(statusMessage).font(.caption).foregroundStyle(.green)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) {
                    Button { save(then: .validate) } label: {
                        if validating {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(T("Validate & Bench", "校验并测速"), systemImage: "gauge.with.needle")
                        }
                    }
                    .disabled(!canSave)

                    Button { save(then: .preview) } label: {
                        Label(T("Play", "试播"), systemImage: "play.fill")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!canSave)

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { showCheatsheet.toggle() }
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .help(T("Toggle Metal Helper Reference", "开关 Metal 辅助函数速查"))
                }
                HStack(spacing: 12) {
                    Button { exportShader() } label: {
                        Label(T("Export", "导出"), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.link).font(.caption)
                    .disabled(busy)
                    Button { NSWorkspace.shared.open(effect.url) } label: {
                        Label(T("External Editor", "外部编辑器"), systemImage: "arrow.up.forward.square")
                    }
                    .buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private var cheatsheetDrawer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(T("Metal Prelude Reference", "Metal 辅助库速查"))
                    .font(.system(size: 12.5, weight: .bold))
                refGroup(T("Uniforms (`u`)", "Uniform 参数 (`u`)"), [
                    ("u.progress", T("0 -> 1 linear", "0 -> 1 线性进度")),
                    ("u.time / u.duration", T("Seconds", "当前秒数 / 总时长")),
                    ("u.win", T("(x, y, w, h) px", "窗口矩形像素")),
                    ("u.size", T("Canvas (w, h) px", "画布尺寸像素")),
                    ("u.cursor", T("Click pos px", "点击坐标像素")),
                    ("u.scale", T("2.0 on Retina", "缩放倍率（Retina 为 2）")),
                    ("u.seed", T("Random 0..1", "随机种子 0..1")),
                    ("u.accent.rgb", T("System accent", "系统强调色")),
                ])
                refGroup(T("Sampling & Geometry", "采样与几何"), [
                    ("sampleWindow(tex, u, p)", T("Smooth sample", "平滑采样窗口")),
                    ("sampleWindowSharp(tex, u, p)", T("Mip 0 (loops)", "循环内防模糊采样")),
                    ("windowCenter(u)", T("Window center", "窗口中心像素")),
                    ("windowSize(u)", T("Window size", "窗口宽高像素")),
                    ("windowSDF(u, p)", T("Rounded SDF", "圆角窗口距离场")),
                    ("canvasEdgeFade(u, p, w)", T("Soft edge fade", "画布边缘柔化")),
                ])
                refGroup(T("Easing & Color", "缓动与颜色"), [
                    ("remap01(x, a, b)", T("Map [a,b]->[0,1]", "区间映射")),
                    ("easeIn/OutCubic(t)", T("Smooth curve", "三次缓动")),
                    ("noise(p) / fbm(p, n)", T("Value noise", "平滑噪声 / FBM")),
                    ("rot(angle)", T("2x2 rotation", "二维旋转矩阵")),
                    ("premul(rgb, a)", T("Premultiply", "转预乘色")),
                    ("over(top, bottom)", T("Alpha blend", "预乘混合")),
                ])
            }
            .padding(14)
        }
        .background(.background.secondary)
    }

    private func refGroup(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(rows, id: \.0) { item in
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.0).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    Text(item.1).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func diagnosticBanner(title: String, lines: [String], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(lines, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 92)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(color.opacity(0.07))
    }

    private var footer: some View {
        HStack {
            Text(T("⌘S Save & Compile · ⌘R Save & Play", "⌘S 保存并编译 · ⌘R 保存并试播"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(T("Done", "完成")) { requestClose() }
                .keyboardShortcut(.cancelAction)
                .disabled(busy)
            Button(T("Save", "保存")) { save() }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!hasEdits || !canSave)
        }
    }

    // MARK: Drafts and application-level close requests

    private func restoreDraft() {
        guard let draft = ShaderDraftStore.shared.read(effect.id) else { return }
        if draft.alreadySaved(to: savedFile) {
            clearDraft()
            return
        }
        // Use the base from the previous editing session. A newer local or
        // synced file remains protected by the normal conflict checks.
        savedFile = draft.original.map { ShaderFile(url: effect.url, source: $0) }
        code = draft.text
        recovered = true
        if savedFile == nil {
            reportFileError(ShaderFile.Conflict.replaced)
        } else {
            _ = checkCurrentVersion()
        }
    }

    private func scheduleDraft() {
        draftTask?.cancel()
        guard !resolved else { return }
        guard hasUnsavedChanges else { clearDraft(); return }
        draftTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            if !Task.isCancelled && !resolved && hasUnsavedChanges { persistDraft() }
        }
    }

    private func persistDraft() {
        do {
            let draft = ShaderDraft(id: effect.id, original: savedFile?.source, text: code)
            try ShaderDraftStore.shared.save(draft)
            draftWarning = nil
        } catch {
            draftWarning = error.localizedDescription
        }
    }

    private func clearDraft() {
        draftTask?.cancel()
        draftTask = nil
        ShaderDraftStore.shared.remove(effect.id)
        draftWarning = nil
        recovered = false
    }

    private func endSession() {
        resolved = true
        ShaderEditingGuard.shared.detach(token: session)
        clearDraft()
    }

    /// Menu quit and an update can bypass the sheet's Done button. A successful
    /// atomic write is sufficient to leave; a pending save must finish first.
    private func confirmDeparture() -> Bool {
        if saving {
            let alert = NSAlert()
            alert.messageText = T("Finishing the shader save", "正在完成着色器保存")
            alert.informativeText = T("Try again when compilation finishes.", "请在编译完成后重试。")
            alert.runModal()
            return false
        }
        guard hasUnsavedChanges else { return true }
        persistDraft()
        let needsCopy = !checkCurrentVersion()
        let alert = NSAlert()
        alert.messageText = T("Save changes to \(effect.url.lastPathComponent)?",
                              "保存对 \(effect.url.lastPathComponent) 的修改？")
        alert.informativeText = needsCopy
            ? T("The original is unavailable or changed. Save a separate copy to keep both versions.",
                "原文件已不可用或发生更改。另存副本可保留当前编辑内容。")
            : T("Discarding also removes the recovery draft.", "放弃修改也会移除本机恢复草稿。")
        alert.addButton(withTitle: needsCopy ? T("Save a Copy", "另存副本") : T("Save", "保存"))
        alert.addButton(withTitle: T("Cancel", "取消")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: T("Discard Changes", "放弃修改")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            do {
                if needsCopy {
                    _ = try createCopy()
                } else if let original = savedFile {
                    savedFile = try library.save(effect, source: code, replacing: original) { _ in }
                } else { return false }
            } catch {
                reportFileError(error)
                return false
            }
        case .alertThirdButtonReturn: break
        default: return false
        }
        endSession()
        dismiss()
        return true
    }

    private func loadSource(reloading: Bool = false) {
        guard !busy else { return }
        do {
            let file = try ShaderFile(reading: effect.url)
            let sequence = effect.compileSequence
            if reloading { library.rescan() }
            guard let current = library.effect(id: effect.id), current.origin == .user,
                  current.url == effect.url else { throw ShaderFile.Conflict.replaced }
            if reloading { clearDraft() }
            if current !== effect {
                resolved = true
                open(current)
                return
            }
            savedFile = file
            code = file.source
            fileError = nil
            report = nil
            statusMessage = nil
            compileError = effect.error
            // Explicitly recompile when a timestamp-preserving edit escaped rescan.
            if reloading && sequence == effect.compileSequence && effect.sourceHash != EffectGuard.hash(file.source) {
                library.compile(effect, source: file.source)
            }
        } catch {
            reportFileError(error)
        }
    }

    private func reportFileError(_ error: Error) {
        fileError = error.localizedDescription
        fileMissing = error as? ShaderFile.Conflict == .deleted
        statusMessage = nil
        report = nil
    }

    private func libraryChanged() {
        guard !saving else { return }
        if savedFile == nil {
            if fileMissing && library.effect(id: effect.id)?.origin == .user {
                if hasEdits { fileMissing = false } else { loadSource() }
            }
            return
        }
        if checkCurrentVersion(), !hasEdits { compileError = effect.error }
    }

    private func checkCurrentVersion() -> Bool {
        guard let savedFile else { return false }
        do {
            try savedFile.check()
            guard library.effect(id: effect.id) === effect else { throw ShaderFile.Conflict.replaced }
            fileError = nil
            return true
        } catch {
            reportFileError(error)
            return false
        }
    }

    private func createCopy() throws -> Effect {
        let id = library.uniqueUserID(base: "\(effect.id)-copy")
        let url = try library.createUserEffect(id: id, source: code)
        guard let copy = library.effect(id: id), copy.origin == .user, copy.url.standardizedFileURL == url.standardizedFileURL else {
            throw ShaderFile.Conflict.replaced
        }
        return copy
    }

    private func saveCopy() {
        guard !busy else { return }
        do {
            let copy = try createCopy()
            endSession()
            open(copy)
        } catch {
            reportFileError(error)
        }
    }

    private func requestClose() {
        if hasUnsavedChanges {
            confirmDiscard = true
        } else {
            dismiss()
        }
    }

    private func save(then action: AfterSave = .done) {
        guard canSave, let original = savedFile else { return }
        guard hasEdits else {
            finish(action)
            return
        }
        statusMessage = nil
        report = nil
        guard effect.origin == .user else {
            compileError = T("Built-in shaders are read-only. Duplicate as a custom shader first.",
                             "内置着色器不可直接覆盖，请先复制为自定义副本。")
            return
        }
        let source = code
        saving = true
        do {
            savedFile = try library.save(effect, source: source, replacing: original) { applied in
                saving = false
                // The editor stays responsive during compilation. A newer edit must
                // never be closed, previewed or validated by an older request.
                guard checkCurrentVersion() else { scheduleDraft(); return }
                if !hasEdits { clearDraft() }
                guard applied, code.utf8.elementsEqual(source.utf8) else { return }
                compileError = effect.error
                guard effect.isReady else { return }
                statusMessage = T("Saved & compiled.", "已保存并编译通过。")
                finish(action)
            }
        } catch {
            saving = false
            reportFileError(error)
        }
    }

    private func finish(_ action: AfterSave) {
        guard checkCurrentVersion() else { return }
        guard let pipeline = effect.pipeline, effect.sourceHash == EffectGuard.hash(code) else {
            compileError = effect.error ?? T("No matching compiled shader yet.", "当前代码尚未编译完成。")
            return
        }
        compileError = nil
        switch action {
        case .done: return
        case .close: dismiss(); return
        case .preview: ExitEngine.shared.preview(effect); return
        case .validate: break
        }
        validating = true
        report = nil
        let src = code
        let revision = effect.revision
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                EffectValidator.validateDetailed(src, pipeline: pipeline)
            }.value
            validating = false
            guard checkCurrentVersion(), code.utf8.elementsEqual(src.utf8),
                  effect.revision == revision, effect.isReady else { return }
            report = res
        }
    }

    private func exportShader() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "metal") ?? .plainText]
        panel.nameFieldStringValue = "\(effect.id).metal"
        if panel.runModal() == .OK, let dest = panel.url {
            if dest.resolvingSymlinksInPath() == effect.url.resolvingSymlinksInPath() {
                if canSave { save() }
                return
            }
            do {
                try code.write(to: dest, atomically: true, encoding: .utf8)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

/// Plain-text monospaced code editor with smart quotes / dashes / autocorrect disabled.
private struct CodeTextView: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = NSTextView()
        tv.isEditable = true
        tv.isSelectable = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        tv.textContainerInset = NSSize(width: 12, height: 12)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.backgroundColor = .textBackgroundColor
        tv.delegate = context.coordinator
        tv.string = text

        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if !tv.string.utf8.elementsEqual(text.utf8) {
            let sel = tv.selectedRange()
            tv.string = text
            let clamped = NSRange(location: min(sel.location, (text as NSString).length), length: 0)
            tv.setSelectedRange(clamped)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextView
        init(_ parent: CodeTextView) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}
