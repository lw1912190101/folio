import AppKit

/// Listens for the global toggle shortcut (⌃⌥⌘F) without intercepting or delaying any keystroke.
final class GlobalHotKey {
    static let shared = GlobalHotKey()

    static let shortcutDisplay = "⌃⌥⌘F"
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var handler: (() -> Void)?

    func configure(enabled: Bool, onTrigger: @escaping () -> Void) {
        handler = onTrigger
        stop()
        guard enabled else { return }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.check(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.matches(event) == true {
                self?.handler?()
                return nil
            }
            return event
        }
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
    }

    private func matches(_ event: NSEvent) -> Bool {
        guard !event.isARepeat else { return false }
        // Mask strictly to shortcut modifiers so Caps Lock / Function / NumericPad never break ⌃⌥⌘F.
        let relevant: NSEvent.ModifierFlags = [.control, .option, .command, .shift]
        let mods = event.modifierFlags.intersection(relevant)
        guard mods == [.control, .option, .command] else { return false }
        if let ch = event.charactersIgnoringModifiers?.lowercased(), ch.unicodeScalars.count == 1,
           let scalar = ch.unicodeScalars.first, scalar.isASCII {
            return ch == "f"
        }
        // Fallback for non-Latin IMEs where charactersIgnoringModifiers isn't ASCII.
        return event.keyCode == 3
    }

    private func check(_ event: NSEvent) {
        guard matches(event) else { return }
        DispatchQueue.main.async { [weak self] in self?.handler?() }
    }
}
