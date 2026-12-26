import AppKit
import QuartzCore

/// Keep timing for the last two inputs only. A close itself is not an edit.
/// No keystrokes, cursor path, titles, or app names are recorded here.
struct CloseInput {
    enum Trigger {
        case approach, corner, button, shortcut, own
        var label: String {
            switch self {
            case .approach: T("Near close controls", "靠近关窗区域")
            case .corner: T("Unconfirmed control", "未确认标准按钮")
            case .button: T("Close button", "已识别关闭按钮")
            case .shortcut: T("Close shortcut", "关窗快捷键")
            case .own: T("Studio window", "工作室窗口")
            }
        }
    }

    private var hint: (owner: pid_t, id: CGWindowID, time: TimeInterval, trigger: Trigger)?
    private var last: TimeInterval?
    private var previous: TimeInterval?
    private var nextProbe: TimeInterval = 0

    mutating func noteInput(at now: TimeInterval) {
        previous = last
        last = now
        hint = nil
    }

    mutating func mark(_ trigger: Trigger, for window: WindowInfo, at now: TimeInterval) {
        hint = (window.pid, window.windowID, now, trigger)
    }

    func trigger(for window: WindowInfo, at now: TimeInterval) -> Trigger? {
        guard let hint, hint.owner == window.pid, hint.id == window.windowID,
              now >= hint.time, now - hint.time < (hint.trigger == .approach ? 1.5 : 0.65)
        else { return nil }
        return hint.trigger
    }

    /// At most one delayed check per burst. A check after switching windows
    /// or closing a window must not capture the window below it.
    mutating func reserveProbe(at now: TimeInterval, interval: TimeInterval) -> Bool {
        guard now >= nextProbe else { return false }
        nextProbe = now + interval
        return true
    }

    func quietForProbe(at now: TimeInterval) -> Bool {
        guard let last else { return false }
        return now - last >= 0.12 && now - last < 1
    }

    func unchanged(since age: TimeInterval, trigger: Trigger?, now: TimeInterval,
                   secondsSince: (CGEventType) -> TimeInterval) -> Bool {
        guard age.isFinite, age >= 0 else { return false }
        let click = trigger == .button || trigger == .corner
        let key = trigger == .shortcut
        if let time = (click || key) ? previous : last, now - time < age { return false }
        // Catch scrolling and dragging, including when the tap was not active.
        for type: CGEventType in [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseDragged] {
            if (click && type == .leftMouseDown) || (key && type == .keyDown) { continue }
            guard secondsSince(type) >= age else { return false }
        }
        return true
    }
}

enum CloseCapture {
    /// Eligibility for unstaged frames only. Never relax the handoff's
    /// geometry, permission, elapsed-time or foreground checks.
    static func ageLimit(stable: Bool, compared: Bool, unchanged: Bool) -> TimeInterval {
        guard unchanged else { return 1 }
        if stable { return 5.5 }
        return compared ? 1 : 4
    }

    static func refreshNeeded(age: TimeInterval?, lastInput: TimeInterval, stable: Bool,
                              timing: CaptureTiming, afterBurst: Bool) -> Bool {
        guard timing.isRecentInteraction(lastInput), lastInput < timing.refresh else { return false }
        guard let age else { return true }
        // If the last capture already includes the last input, leave it alone.
        guard age.isFinite, age > lastInput else { return false }
        let minAge = stable ? timing.refresh - 0.5 : (afterBurst ? 1.1 : 1.6)
        return age >= minAge
    }

    /// A click within the close corner can start speculative capture, never
    /// hold an event. AX must still confirm the actual button before a hold.
    static func closeCorner(_ point: CGPoint, window: WindowInfo) -> Bool {
        let box = window.frame
        return box.contains(point) && point.x - box.minX < 48 && point.y - box.minY < 42
    }

    static func detail(trigger: CloseInput.Trigger?, snapshot: Snapshot?,
                       diagnostics d: SnapshotDiagnostics, fallback: ExitStyle.Reason?,
                       limit: TimeInterval, staged: Bool = false) -> String {
        var parts = [trigger?.label ?? T("Window event", "窗口通知")]
        if let ms = snapshot?.captureMS ?? d.captureMS, ms.isFinite, ms >= 0 {
            parts.append(String(format: T("Capture %.0f ms", "截图 %.0f ms"), ms))
        }
        if let age = snapshot?.age ?? d.cacheAge, age.isFinite, age >= 0 {
            parts.append(String(format: T("Frame age %.2f s", "画面 %.2f 秒"), age))
        }
        if !staged {
            if d.inFlight { parts.append(T("Capture pending", "新截图仍在进行")) }
            else if fallback == .unavailable || fallback == .stale, let why = d.failure { parts.append(why.label) }
            if let snapshot, snapshot.age >= 1, limit > 1, fallback == nil {
                parts.append(snapshot.isStable ? T("Stable sample", "画面采样稳定") : T("Quiet window", "无新增操作"))
            }
            if fallback == .stale {
                parts.append(String(format: T("Limit %.1f s", "有效期 %.1f 秒"), limit))
            }
        }
        return parts.joined(separator: " · ")
    }
}
