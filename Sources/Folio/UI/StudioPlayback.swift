import AppKit
import SwiftUI

/// One finite, user-initiated run. A paused panel has no timer or display link.
@MainActor final class StudioPlayback: ObservableObject {
    @Published private(set) var progress: Double
    @Published private(set) var playing = false
    @Published private(set) var poster = true
    private var task: Task<Void, Never>?

    init(progress: Double) { self.progress = progress }

    func pause() {
        task?.cancel()
        task = nil
        if playing { playing = false }
    }

    func setPoster(_ value: Double) {
        guard poster else { return }
        progress = value
    }

    func seek(_ value: Double) {
        pause()
        poster = false
        progress = min(max(value, 0), 1)
    }

    func toggle(seconds: Double) {
        if playing { pause(); return }
        start(seconds: seconds, from: poster || progress >= 1 ? 0 : progress)
    }

    func start(seconds: Double, from initial: Double = 0) {
        guard seconds.isFinite, seconds > 0,
              NSApp?.windows.contains(where: { $0 is FolioWindow && $0.occlusionState.contains(.visible) }) == true else { return }
        seek(initial)
        playing = true
        let origin = CACurrentMediaTime()
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                progress = min(1, initial + (CACurrentMediaTime() - origin) / seconds)
                if progress >= 1 {
                    playing = false
                    task = nil
                    return
                }
            }
        }
    }

    deinit { task?.cancel() }
}

extension View {
    @MainActor func studioPlaybackLifecycle(_ playback: StudioPlayback) -> some View {
        onDisappear { playback.pause() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if note.object is FolioWindow { playback.pause() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                guard let window = note.object as? FolioWindow,
                      !window.occlusionState.contains(.visible) else { return }
                playback.pause()
            }
            .onGeometryChange(for: Bool.self) { proxy in
                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { if !$0 { playback.pause() } }
    }
}

struct StudioTimeline: View {
    @ObservedObject var playback: StudioPlayback
    let label: String
    let time: String
    let toggle: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 15) {
            Button(action: toggle) {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .offset(x: playback.playing ? 0 : 1)
                    .frame(width: 36, height: 36)
                    .foregroundStyle(Studio.onAccent)
                    .background(Studio.accent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.playing ? T("Pause", "暂停") : T("Play", "播放"))
            .help(playback.playing ? T("Pause", "暂停") : T("Play", "播放"))

            GeometryReader { proxy in
                let usable = max(1, proxy.size.width - 14)
                let x = 7 + usable * playback.progress
                ZStack(alignment: .leading) {
                    Capsule().fill(Studio.hairline).frame(height: 5)
                    Capsule().fill(Studio.accent).frame(width: x, height: 5)
                    Circle().fill(Studio.accent)
                        .overlay(Circle().strokeBorder(Studio.paper, lineWidth: 2))
                        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                        .frame(width: 15, height: 15)
                        .offset(x: x - 7.5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in playback.seek((value.location.x - 7) / usable) })
            }
            .frame(minWidth: 60, idealHeight: 30, maxHeight: 30)
            .focusable()
            .onMoveCommand { direction in
                switch direction {
                case .left, .down: playback.seek(playback.progress - 0.02)
                case .right, .up: playback.seek(playback.progress + 0.02)
                default: break
                }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(time)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .decrement: playback.seek(playback.progress - 0.05)
                case .increment: playback.seek(playback.progress + 0.05)
                @unknown default: break
                }
            }
            Text(time)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Studio.ink)
                .fixedSize()
                .accessibilityHidden(true)
        }
        .frame(height: 36)
        .opacity(enabled ? 1 : 0.55)
    }
}

/// Text-only segments keep the same shape and contrast in both appearances.
struct StudioSegments<Value: Hashable>: View {
    let values: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(values, id: \.self) { item in
                let selected = selection == item
                Button { selection = item } label: {
                    Text(title(item))
                        .font(.system(size: 13, weight: selected ? .medium : .regular))
                        .foregroundStyle(selected ? Studio.ink : Studio.muted)
                        .padding(.horizontal, 13).frame(height: 29)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 8).fill(Studio.panel)
                                    .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Studio.hairline.opacity(0.68), in: RoundedRectangle(cornerRadius: 10))
        .fixedSize()
    }
}

/// Match the bounds used by the Metal stage. The print is a demo asset and
/// contains no content from a user's captured windows.
struct StudioCrane: View {
    let image: NSImage?

    var body: some View {
        GeometryReader { proxy in
            let width = min(proxy.size.width * 0.435, proxy.size.height * 0.72 * 720 / 460)
            StudioPrint(image: image)
                .frame(width: width, height: width * 460 / 720)
                .shadow(color: .black.opacity(0.29), radius: 15, y: 9)
                .position(x: proxy.size.width * 0.476, y: proxy.size.height * 0.50)
        }
        .allowsHitTesting(false)
    }
}
