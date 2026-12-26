import SwiftUI

/// Keep the original values for a press-and-hold comparison at the exact same frame.
/// Dragging changes a local draft. Only its final values are persisted.
struct EffectParameterPanel: View {
    @ObservedObject var effect: Effect
    var event: WindowEvent?
    @ObservedObject private var settings = Settings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [String: Double]?
    @State private var original: [String: Double]?
    @GestureState private var holding = false
    @State private var comparePinned = false
    @State private var progress = 0.36
    @State private var playing = false

    private var current: [String: Double] {
        draft ?? settings.effectParameters[effect.id] ?? [:]
    }

    private var target: WindowEvent {
        event ?? WindowEvent.allCases.first(where: effect.meta.events.contains) ?? .close
    }

    private var duration: TimeInterval {
        effect.meta.playbackDuration(speed: settings.speed(for: target))
    }

    private var comparing: Bool { holding || comparePinned }
    private var preview: [String: Double] { comparing ? (original ?? current) : current }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(effect.meta.displayName).font(.headline).lineLimit(1)
                Spacer()
                Button(T("Done", "完成")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            EffectThumbnail(effect: effect, animate: false,
                            parameterPreview: EffectParameters.resolve(effect.meta, overrides: preview),
                            event: target, progress: progress, artwork: .tactile)
                .frame(height: 168)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            timeline
            ForEach(effect.meta.parameters) { parameter in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(parameter.displayName).lineLimit(1)
                        Spacer()
                        Text(parameter.bounded(preview[parameter.id]), format: .number.precision(.significantDigits(1...5)))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: value(parameter), in: parameter.range, step: parameter.step,
                           onEditingChanged: edit)
                        .accessibilityLabel(parameter.displayName)
                        .disabled(comparing)
                }
            }
            Divider()
            HStack(spacing: 12) {
                Button(T("Reset", "恢复默认")) {
                    playing = false
                    comparePinned = false
                    settings.effectParameters[effect.id] = nil
                    draft = nil
                }
                .disabled(current.isEmpty)
                Spacer(minLength: 2)
                compare
                Button { EffectLibrary.shared.playPreview(effect, event: target) } label: {
                    Image(systemName: "play.rectangle").font(.title3)
                }
                .buttonStyle(.borderless)
                .help(T("Play on screen", "在屏幕上试播"))
                .accessibilityLabel(T("Play on screen", "在屏幕上试播"))
                .disabled(!effect.isReady)
            }
        }
        .padding(18)
        .frame(width: 360)
        .onAppear { original = current; comparePinned = false }
        .onDisappear { playing = false; edit(false) }
    }

    private var compare: some View {
        Text(comparing ? T("Before", "调整前") : T("Hold for before", "按住看调整前"))
            .font(.callout.weight(.medium))
            .foregroundStyle(comparing ? Studio.onAccent : Studio.accent)
            .frame(width: 112, height: 26)
            .background(comparing ? Studio.accent : Studio.wash, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($holding) { _, state, _ in state = true })
            .onChange(of: holding) {
                if holding { playing = false; comparePinned = false }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(comparing ? T("Show adjustments", "查看调整结果") : T("Show before", "查看调整前"))
            .accessibilityAction { playing = false; comparePinned.toggle() }
    }

    private var timeline: some View {
        HStack(spacing: 10) {
            Button {
                if progress >= 1 { progress = 0 }
                playing.toggle()
            } label: {
                Image(systemName: playing ? "pause.fill" : progress >= 1 ? "arrow.counterclockwise" : "play.fill")
                    .frame(width: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? T("Pause", "暂停") : T("Play", "播放"))
            Slider(value: $progress, in: 0...1, onEditingChanged: { if $0 { playing = false } })
                .accessibilityLabel(T("Preview position", "预览进度"))
            Text(String(format: "%.2f / %.2f s", progress * duration, duration))
                .font(.caption.monospacedDigit()).foregroundStyle(Studio.muted)
        }
        .task(id: playing) {
            guard playing else { return }
            let position = progress
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled && playing {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                progress = PreviewPosition.advanced(from: position, elapsed: elapsed, duration: duration)
                if progress >= 1 { playing = false; return }
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
    }

    private func value(_ parameter: EffectParameter) -> Binding<Double> {
        Binding {
            parameter.bounded(preview[parameter.id])
        } set: { newValue in
            var values = current
            let bounded = parameter.bounded(newValue)
            values[parameter.id] = Float(bounded) == Float(parameter.initial) ? nil : bounded
            if draft != nil { draft = values } else { commit(values) }
        }
    }

    private func edit(_ editing: Bool) {
        if editing {
            playing = false
            comparePinned = false
            if progress == 0 || progress == 1 { progress = 0.36 }
            draft = current
        } else if let values = draft {
            commit(values)
            draft = nil
        }
    }

    private func commit(_ values: [String: Double]) {
        if values != (settings.effectParameters[effect.id] ?? [:]) {
            settings.effectParameters[effect.id] = values.isEmpty ? nil : values
        }
    }
}
