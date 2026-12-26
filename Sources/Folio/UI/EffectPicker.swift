import SwiftUI

/// A user can preview a compatible shader before its first compilation. A
/// runtime window capture never waits for this path.
extension EffectLibrary {
    func playPreview(_ effect: Effect, event: WindowEvent? = nil,
                     stillSelected: @escaping () -> Bool = { true }) {
        whenReady(effect) { [weak self, weak effect] ready in
            guard ready, let effect, self?.effect(id: effect.id) === effect,
                  event.map(effect.meta.events.contains) ?? true, stillSelected() else { return }
            ExitEngine.shared.preview(effect, event: event)
        }
    }
}

/// Describe precisely what this event can play, even while shaders are compiling.
struct AssignmentPreview {
    let assignment: Assignment
    let fixed: Effect?
    let shuffle: [Effect]

    init(_ assignment: Assignment, for event: WindowEvent, settings: Settings = .shared,
         library: EffectLibrary = .shared) {
        self.assignment = assignment
        fixed = assignment.effectID.flatMap { library.effect(id: $0) }
        shuffle = assignment == .random
            ? library.selectableEffects(for: event, excluding: settings.shuffleExcluded) : []
        canPlay = assignment == .random ? !shuffle.isEmpty
            : fixed?.isSelectable == true && fixed?.meta.events.contains(event) == true
    }

    let canPlay: Bool

    func play(_ event: WindowEvent, preferred: Effect? = nil, bundleID: String? = nil,
              library: EffectLibrary = .shared, settings: Settings = .shared) {
        guard canPlay, let effect = fixed ?? preferred ?? shuffle.randomElement() else { return }
        let original = assignment
        library.playPreview(effect, event: event) {
            let current = bundleID.flatMap { settings.appOverrides[$0]?[event] } ?? settings.assignment(for: event)
            return original == current && (current != .random || !settings.shuffleExcluded.contains(effect.id))
        }
    }

    var title: String {
        switch assignment {
        case .off: T("Off", "关闭")
        case .random: canPlay ? T("Shuffle", "随机") : T("Empty shuffle", "随机池为空")
        case .effect(let id): fixed?.meta.displayName ?? id
        }
    }

    var subtitle: String {
        switch assignment {
        case .off: T("Nothing plays.", "不播放特效。")
        case .random:
            switch shuffle.count {
            case 0: T("Use a card’s menu to include it in shuffle.", "在特效库的卡片菜单中选择「加入随机池」。")
            case 1: T("Only one effect is available for this event.", "此事件的随机池中只有一个可用特效。")
            default: T("Shuffle among \(shuffle.count) effects.", "从 \(shuffle.count) 个可用特效中随机播放。")
            }
        case .effect:
            canPlay ? fixed?.meta.displayDescription ?? "" : T("Unavailable for this event.", "此事件暂时无法使用该特效。")
        }
    }
}

/// One "what plays when…" row: a live preview of the current choice that opens a visual chooser.
struct EffectAssignmentRow: View {
    let event: WindowEvent
    @ObservedObject var settings = Settings.shared
    @ObservedObject var library = EffectLibrary.shared
    @State private var choosing = false

    var body: some View {
        let current = settings.assignment(for: event)
        let preview = AssignmentPreview(current, for: event, settings: settings, library: library)
        LabeledContent {
            HStack(spacing: 8) {
                Button { choosing = true } label: {
                    HStack(spacing: 10) {
                        AssignmentArt(preview: preview, event: event)
                            .frame(width: 84, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preview.title).foregroundStyle(.primary)
                            Text(preview.subtitle).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(width: 190, alignment: .leading)
                        Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(T("Choose with previews", "看着预览来选"))
                .popover(isPresented: $choosing, arrowEdge: .leading) {
                    EffectChooser(event: event) { choosing = false }
                }
                Button {
                    preview.play(event, library: library, settings: settings)
                } label: {
                    Image(systemName: "play.circle")
                        .font(.title3)
                        .foregroundStyle(!preview.canPlay ? Color.secondary.opacity(0.35) : Color.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(!preview.canPlay)
                .help(preview.canPlay ? T("Preview on screen", "在屏幕上试播") : preview.subtitle)
            }
        } label: {
            Label(event.title, systemImage: event.symbol)
        }
    }
}

/// Popover grid of every effect for an event, with hover previews.
struct EffectChooser: View {
    let event: WindowEvent
    var done: () -> Void
    @ObservedObject var settings = Settings.shared
    @ObservedObject var library = EffectLibrary.shared

    @State private var search = ""
    @State private var favoritesOnly = false
    @StateObject private var artwork = StudioArtwork()
    private let columns = [GridItem(.adaptive(minimum: 162, maximum: 202), spacing: 12)]

    var body: some View {
        let current = settings.assignment(for: event)
        let query = LibraryQuery(search, filter: favoritesOnly ? .favorites : .all, favorites: settings.favoriteEffects)
        let effects = library.selectableEffects(for: event).filter(query.matches)
        let shuffled = AssignmentPreview(.random, for: event, settings: settings, library: library)
        let showOptions = !query.searching && !favoritesOnly
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Label(event.title, systemImage: event.symbol).font(.headline).foregroundStyle(Studio.ink)
                    Spacer()
                    Button {
                        search = ""
                        favoritesOnly = false
                        DispatchQueue.main.async { proxy.scrollTo(current, anchor: .center) }
                    } label: {
                        Label(T("Current", "定位当前"), systemImage: "scope")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!AssignmentPreview(current, for: event).canPlay && current.effectID != nil)
                    Button { favoritesOnly.toggle() } label: {
                        Image(systemName: favoritesOnly ? "heart.fill" : "heart")
                            .foregroundStyle(favoritesOnly ? Studio.coral : Studio.muted)
                            .frame(width: 22)
                    }
                    .buttonStyle(.plain)
                    .help(T("Favorites only", "仅看收藏"))
                    .accessibilityLabel(T("Favorites only", "仅看收藏"))
                    .accessibilityAddTraits(favoritesOnly ? .isSelected : [])
                    LibrarySearch(text: $search, focusOnAppear: true).frame(width: 190)
                }
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                        if showOptions {
                            ChoiceTile(selected: current == .off, title: T("Off", "关闭"),
                                       subtitle: T("Nothing plays.", "不播放特效。"),
                                       art: { SymbolArt(symbol: "nosign", muted: true) },
                                       action: { pick(.off) }).id(Assignment.off)
                            ChoiceTile(selected: current == .random, title: shuffled.title, subtitle: shuffled.subtitle,
                                       art: { SymbolArt(symbol: "shuffle", muted: !shuffled.canPlay) },
                                       action: { pick(.random) }).id(Assignment.random)
                        }
                        ForEach(effects) { effect in
                            EffectTile(effect: effect, event: event, selected: current == .effect(effect.id),
                                       cover: artwork.covers[StudioArtwork.style(for: effect.id)]) {
                                pick(.effect(effect.id))
                            }
                            .id(Assignment.effect(effect.id))
                        }
                    }
                    .padding(2)
                    if !showOptions && effects.isEmpty {
                        VStack(spacing: 12) {
                            Text(T("No matching effects", "没有匹配的特效")).foregroundStyle(Studio.muted)
                            Button(T("Show All", "查看全部")) { favoritesOnly = false; search = "" }
                        }.frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                .onAppear { DispatchQueue.main.async { proxy.scrollTo(current, anchor: .center) } }
                .onChange(of: effects.map(\.id)) {
                    if showOptions { proxy.scrollTo(current, anchor: .center) }
                    else if let first = effects.first { proxy.scrollTo(Assignment.effect(first.id), anchor: .top) }
                }
            }
        }
        .padding(16)
        .frame(width: 580, height: 478)
        .background(Studio.paper)
    }

    private func pick(_ a: Assignment) {
        settings.assignments[event] = a
        done()
    }
}

private struct EffectTile: View {
    @ObservedObject var effect: Effect
    let event: WindowEvent
    let selected: Bool
    let cover: NSImage?
    let action: () -> Void
    @State private var hovering = false
    @State private var replay = 0

    var body: some View {
        ChoiceTile(selected: selected, hovering: hovering, title: effect.meta.displayName,
                   subtitle: effect.meta.displayDescription ?? "",
                   art: {
                       StudioPrint(image: cover).overlay {
                           if hovering {
                               EffectThumbnail(effect: effect, replay: replay, event: event)
                                   .allowsHitTesting(false)
                           }
                       }
                   }, action: action)
            .overlay(alignment: .topTrailing) {
                if hovering {
                    Button { EffectLibrary.shared.playPreview(effect, event: event) } label: {
                        Image(systemName: "play.fill").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white).frame(width: 24, height: 24)
                            .background(Circle().fill(.black.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                    .accessibilityLabel(T("Play on screen", "在屏幕上播放"))
                    .help(T("Play on screen", "在屏幕上播放"))
                }
            }
            .onHover { h in
                hovering = h
                if h { replay += 1 }
            }
    }
}

private struct ChoiceTile<Art: View>: View {
    let selected: Bool
    var hovering = false
    let title: String
    let subtitle: String
    @ViewBuilder let art: () -> Art
    let action: () -> Void
    @State private var ownHover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                art()
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? Studio.accent : Color.primary.opacity(0.1), lineWidth: selected ? 2.5 : 1))
                HStack(spacing: 4) {
                    Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Studio.accent) }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 10).fill(
                selected ? Studio.accent.opacity(0.12) : (hovering || ownHover) ? Color.primary.opacity(0.06) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.leading)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { ownHover = $0 }
    }
}

/// Preview art for the current choice.
struct AssignmentArt: View {
    let preview: AssignmentPreview
    let event: WindowEvent

    var body: some View {
        switch preview.assignment {
        case .off: SymbolArt(symbol: "nosign", muted: true)
        case .random: SymbolArt(symbol: "shuffle", muted: !preview.canPlay)
        case .effect:
            if let e = preview.fixed, preview.canPlay {
                EffectThumbnail(effect: e, animate: false, event: event)
            } else {
                SymbolArt(symbol: "questionmark", muted: true)
            }
        }
    }
}

/// The thumbnail backdrop with a symbol on it, for "Off" and "Shuffle".
struct SymbolArt: View {
    let symbol: String
    let muted: Bool

    var body: some View {
        ZStack {
            if muted {
                Color.primary.opacity(0.06)
            } else {
                Studio.thumbBackdrop
            }
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white.opacity(0.92)))
        }
    }
}
