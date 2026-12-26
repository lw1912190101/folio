import SwiftUI

enum EffectFilter: String, CaseIterable, Identifiable {
    case all, exit, open, favorites, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: T("All", "全部")
        case .exit: T("Closing", "退场")
        case .open: T("Opening", "登场")
        case .favorites: T("Favorites", "收藏")
        case .custom: T("Custom", "自定义")
        }
    }
}

/// The gallery and event chooser search the same bilingual metadata, even
/// when the matching pipeline hasn't been requested yet.
struct LibraryQuery {
    let filter: EffectFilter
    let favorites: Set<String>
    private let terms: [String]

    init(_ search: String, filter: EffectFilter = .all, favorites: Set<String> = []) {
        self.filter = filter
        self.favorites = favorites
        terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var searching: Bool { !terms.isEmpty }
    func matches(_ effect: Effect) -> Bool {
        switch filter {
        case .all: break
        case .exit: guard effect.meta.events.contains(where: { $0 != .open }) else { return false }
        case .open: guard effect.meta.events.contains(.open) else { return false }
        case .favorites: guard favorites.contains(effect.id) else { return false }
        case .custom: guard effect.origin == .user else { return false }
        }
        guard searching else { return true }
        let text = [effect.id, effect.meta.name, effect.meta.nameZh, effect.meta.description,
                    effect.meta.descriptionZh, effect.meta.author].compactMap { $0 }.joined(separator: " ")
        return terms.allSatisfy { text.localizedStandardContains($0) }
    }

    /// Keep the familiar eight prints at the top. Spread other built-ins
    /// across print families, preserving their localized order within a family.
    func gallery(_ effects: [Effect]) -> [Effect] {
        let visible = effects.filter(matches)
        guard !searching, filter != .favorites, filter != .custom else { return visible }
        let featured = ["confetti", "origami-fold", "pixel-dissolve", "venetian",
                        "sparkle", "bloom", "gilded-edge", "fireflies"]
        let builtin = visible.filter(\.isBuiltIn)
        var cards = visible.filter { !$0.isBuiltIn }
        cards += featured.compactMap { id in builtin.first { $0.id == id } }
        let remainder = builtin.reversed().filter { !featured.contains($0.id) }
        var groups = Dictionary(grouping: remainder) { StudioArtwork.style(for: $0.id) }
        while !groups.isEmpty {
            let previous = cards.last.map { StudioArtwork.style(for: $0.id) }
            let choices = StylePreset.allCases.filter { groups[$0] != nil && ($0 != previous || groups.count == 1) }
            guard let next = choices.max(by: { (groups[$0]?.count ?? 0) < (groups[$1]?.count ?? 0) }),
                  let card = groups[next]?.popLast() else { break }
            cards.append(card)
            if groups[next]?.isEmpty == true { groups[next] = nil }
        }
        return cards
    }

    func target(for events: Set<WindowEvent>, preferred: WindowEvent) -> WindowEvent? {
        if filter == .open { return events.contains(.open) ? .open : nil }
        if events.contains(preferred), filter != .exit || preferred != .open { return preferred }
        return WindowEvent.allCases.first { events.contains($0) && (filter != .exit || $0 != .open) }
    }
}

struct LibrarySearch: View {
    @Binding var text: String
    var focusOnAppear = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel(T("Find an effect", "查找特效"))
            TextField(T("Search effects", "搜索特效"), text: $text)
                .textFieldStyle(.plain)
                .foregroundStyle(Studio.ink)
                .focused($focused)
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel(T("Clear search", "清空搜索"))
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Studio.muted)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Studio.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(focused ? Studio.accent : Studio.hairline))
        .onAppear { if focusOnAppear { focused = true } }
    }
}

struct LibraryFavorite: View {
    let effect: Effect
    @ObservedObject private var settings = Settings.shared
    var body: some View {
        let favorite = settings.favoriteEffects.contains(effect.id)
        let label = favorite ? T("Remove from favorites", "取消收藏") : T("Add to favorites", "加入收藏")
        Button {
            if favorite { settings.favoriteEffects.remove(effect.id) }
            else { settings.favoriteEffects.insert(effect.id) }
        } label: {
            Image(systemName: favorite ? "heart.fill" : "heart")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(favorite ? Color(red: 0.76, green: 0.23, blue: 0.17) : Studio.pineTeal)
                .frame(width: 28, height: 28)
                .background(Color(red: 1, green: 0.99, blue: 0.94), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel("\(label) · \(effect.meta.displayName)")
    }
}
