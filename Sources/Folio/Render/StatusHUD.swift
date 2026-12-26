import AppKit
import SwiftUI

/// Subtle, non-activating frosted-glass HUD toast shown briefly when toggling Folio via hotkey or quick pause.
final class StatusHUD {
    static let shared = StatusHUD()

    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?

    func show(symbol: String, title: String, subtitle: String? = nil, tint: Color = .accentColor) {
        guard Settings.shared.showHUD, NSApp != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.present(symbol: symbol, title: title, subtitle: subtitle, tint: tint)
        }
    }

    private func present(symbol: String, title: String, subtitle: String?, tint: Color) {
        dismissWork?.cancel()

        let content = HUDPillView(symbol: symbol, title: title, subtitle: subtitle, tint: tint)
        let host = NSHostingView(rootView: content)
        let size = host.fittingSize
        let width = max(size.width, 210)
        let height = max(size.height, 48)

        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            let created = NSPanel(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.ignoresMouseEvents = true
            created.level = .statusBar
            created.hidesOnDeactivate = false
            created.isReleasedWhenClosed = false
            created.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel = created
            p = created
        }

        host.frame = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        p.contentView = host

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let sf = screen?.visibleFrame {
            let origin = CGPoint(x: sf.midX - width / 2, y: sf.minY + 46)
            p.setFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)), display: true)
        }

        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            p.animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self] in
            guard let panel = self?.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                panel.animator().alphaValue = 0
            }, completionHandler: {
                panel.orderOut(nil)
            })
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}

private struct HUDPillView: View {
    let symbol: String
    let title: String
    let subtitle: String?
    let tint: Color

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
    }
}
