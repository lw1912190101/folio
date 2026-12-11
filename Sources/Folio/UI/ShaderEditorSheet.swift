import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Built-in live Metal Shader Studio with real-time compilation, GPU frame-time meter,
/// validation checks, export, and a collapsible Metal prelude cheatsheet.
struct ShaderEditorSheet: View {
    @ObservedObject var effect: Effect
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var savedCode = ""
    @State private var compileError: String?
    @State private var report: EffectValidator.Report?
    @State private var validating = false
    @State private var statusMessage: String?
    @State private var showCheatsheet = false
    @State private var confirmDiscard = false

    private var hasUnsavedChanges: Bool { code != savedCode }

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
            if let err = compileError {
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
        .onAppear { loadSource() }
        .confirmationDialog(
            T("You have unsaved shader changes.", "当前着色器有未保存的修改。"),
            isPresented: $confirmDiscard,
            titleVisibility: .visible
        ) {
            Button(T("Save & Close", "保存并关闭")) {
                if save() { dismiss() }
            }
            Button(T("Discard Changes", "放弃修改"), role: .destructive) {
                dismiss()
            }
            Button(T("Continue Editing", "继续编辑"), role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            EffectThumbnail(effect: effect)
                .frame(width: 156, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.quaternary))
                .onTapGesture { saveAndPreview() }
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
                    Label(String(format: "%.2fs", effect.meta.duration), systemImage: "timer")
                    Label(effect.meta.padding.map { "\(Int($0)) pt" } ?? T("Full Screen", "全屏画布"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .font(.caption).foregroundStyle(.secondary)
                if let statusMessage {
                    Text(statusMessage).font(.caption).foregroundStyle(.green)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) {
                    Button { validate() } label: {
                        if validating {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(T("Validate & Bench", "校验并测速"), systemImage: "gauge.with.needle")
                        }
                    }
                    .disabled(validating)

                    Button { saveAndPreview() } label: {
                        Label(T("Play", "试播"), systemImage: "play.fill")
                    }
                    .keyboardShortcut("r", modifiers: .command)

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
            Button(T("Save", "保存")) { save() }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!hasUnsavedChanges)
        }
    }

    private func loadSource() {
        let src = (try? String(contentsOf: effect.url, encoding: .utf8)) ?? ""
        code = src
        savedCode = src
        compileError = effect.error
    }

    private func requestClose() {
        if hasUnsavedChanges {
            confirmDiscard = true
        } else {
            dismiss()
        }
    }

    @discardableResult
    private func save() -> Bool {
        statusMessage = nil
        report = nil
        guard effect.origin == .user else {
            compileError = T("Built-in shaders are read-only. Duplicate as a custom shader first.",
                             "内置着色器不可直接覆盖，请先复制为自定义副本。")
            return false
        }
        do {
            try code.write(to: effect.url, atomically: true, encoding: .utf8)
            savedCode = code
            EffectLibrary.shared.compile(effect, synchronously: true)
            compileError = effect.error
            if compileError == nil {
                statusMessage = T("Saved & compiled.", "已保存并编译通过。")
                return true
            }
        } catch {
            compileError = error.localizedDescription
        }
        return false
    }

    private func saveAndPreview() {
        if hasUnsavedChanges { guard save() else { return } }
        if effect.isReady { ExitEngine.shared.preview(effect) }
    }

    private func validate() {
        if hasUnsavedChanges { _ = save() }
        validating = true
        report = nil
        let src = code
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                EffectValidator.validateDetailed(src)
            }.value
            validating = false
            report = res
            if res.passed { compileError = nil }
        }
    }

    private func exportShader() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "metal") ?? .plainText]
        panel.nameFieldStringValue = "\(effect.id).metal"
        if panel.runModal() == .OK, let dest = panel.url {
            try? code.write(to: dest, atomically: true, encoding: .utf8)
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
        if tv.string != text {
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
