import AppKit
import Metal
import ScreenCaptureKit
import SwiftUI

struct HealthCheckView: View {
    @State private var running = false
    @State private var rows: [Check] = []
    private struct Check: Identifiable {
        let name: String
        let detail: String
        let ok: Bool?
        var id: String { name }
        init(_ name: String, _ detail: String, _ ok: Bool?) {
            self.name = name; self.detail = detail; self.ok = ok
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Performance check", "性能自检"),
                subtitle: T("Tests only this Folio window. No images are saved.",
                            "仅使用当前 Folio 窗口测试截图，画面不保存。")) {
                Button {
                    running = true
                    Task { await run() }
                } label: {
                    if running { ProgressView().controlSize(.small) }
                    else { Label(T("Run checks", "一键自检"), systemImage: "stethoscope") }
                }.disabled(running).controlSize(.small)
            }
            if !rows.isEmpty {
                StudioCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(rows) { row in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Image(systemName: row.ok == true ? "checkmark.circle.fill" :
                                    row.ok == false ? "exclamationmark.triangle.fill" : "minus.circle")
                                    .foregroundStyle(row.ok == false ? Color.orange : row.ok == nil ? .secondary : Studio.accent)
                                Text(row.name).fontWeight(.medium).frame(width: 92, alignment: .leading)
                                Text(row.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }.font(.callout)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @MainActor private func run() async {
        defer { running = false }
        let ax = AX.isTrusted(), screen = SnapshotService.hasPermission
        let engine = ExitEngine.shared, library = EffectLibrary.shared
        let window = NSApp.windows.first { $0 is FolioWindow && $0.isVisible }
        rows = [Check(T("Accessibility", "辅助功能"), ax && engine.running
                       ? T("Window monitoring active", "窗口监控运行中")
                       : T("Check Accessibility and relaunch Folio.", "请检查辅助功能授权并重新启动。"), ax && engine.running)]
        if screen, let window, window.windowNumber > 0 {
            let id = CGWindowID(window.windowNumber)
            let result = await Self.testCapture(id: id)
            rows.append(Check(T("Capture", "截图链路"), result ? T("Folio window captured in memory", "已在内存中验证工作室截图")
                : T("Keep this window visible and retry.", "请保持工作室可见并重试。"), result))
        } else {
            rows.append(Check(T("Capture", "截图链路"), screen ? T("No visible Studio window", "工作室不可见") :
                T("Screen Recording is off. Exits can use particles.", "未授权屏幕录制，退场仍可使用粒子。"), nil))
        }
        let candidate = library.effects.first { $0.isReady && $0.isBuiltIn && $0.meta.events.contains(.close) }
            ?? library.effects.first { $0.isBuiltIn && $0.isSelectable && $0.meta.events.contains(.close) }
        if let effect = candidate {
            let ready: Bool = await withCheckedContinuation { c in
                library.whenReady(effect) { c.resume(returning: $0) }
            }
            var ok = false
            if ready, let pipeline = effect.pipeline {
                let parameters = EffectParameters.values(for: effect)
                ok = await Task.detached(priority: .utility) {
                    Self.draw(pipeline, parameters: parameters)
                }.value
            }
            rows.append(Check(T("Metal", "渲染链路"), ok
                ? T("Offscreen draw and readback passed", "离屏绘制与像素回读通过")
                : T("Could not render a test frame.", "测试帧未能正常绘制。"), ok))
        } else {
            rows.append(Check(T("Metal", "渲染链路"), T("No eligible bundled shader", "没有可用的内置退场特效"), false))
        }
        let memory = ResourceBudget.shared.snapshot
        let mb = Double(memory.total) / 1_048_576
        let amount = String(format: "%.1f / %d MB", mb, memory.limit / 1_048_576)
        let under = memory.total <= memory.limit
        rows.append(Check(T("Graphics", "图形缓存"), amount + (under ? T(" · Within budget", " · 预算内")
            : T(" · Recheck after the animation", " · 动画结束后再复查")), under))
        let errors = library.effects.filter { $0.stoppedByGuard || $0.error != nil }
        let faults = PerformanceHistory.shared.report(hours: 24).total.failures
        let guarded = errors.prefix(3).map(\.id).joined(separator: ", ")
        let trouble = T("\(faults) GPU errors · \(errors.count) flagged effects", "GPU 异常 \(faults) 次 · 已发现异常特效 \(errors.count) 个")
        rows.append(Check(T("Issues", "异常记录"), trouble + (guarded.isEmpty ? "" : " · " + guarded),
                          errors.isEmpty && faults == 0))
    }

    private static func testCapture(id: CGWindowID) async -> Bool {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: {
                $0.windowID == id && $0.owningApplication?.processID == getpid()
            }), SnapshotService.hasPermission else { return false }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.width = 192
            config.height = 128
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return image.width > 0 && image.height > 0
        } catch { return false }
    }

    nonisolated private static func draw(_ pipeline: MTLRenderPipelineState, parameters: SIMD4<Float>) -> Bool {
        guard let demo = Images.demoWindow(size: CGSize(width: 320, height: 180), scale: 1),
              let texture = Renderer.shared.makeTexture(from: demo),
              let off = OffscreenRenderer(width: 320, height: 180) else { return false }
        var u = ExitUniforms()
        u.size = SIMD2(320, 180)
        u.win = SIMD4(0, 0, 320, 180)
        u.duration = 1; u.params = parameters; u.hasSnapshot = 1
        guard let data = off.renderBytes(pipeline, uniforms: u, texture: texture) else { return false }
        return data.contains(where: { $0 != 0 })
    }
}
