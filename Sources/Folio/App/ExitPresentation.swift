import Foundation

/// Only signed, bundled shaders can opt out of reading a window texture by name.
/// A local shader with the same filename is never trusted to implement this contract.
enum ExitStyle: Equatable {
    case particles, hybrid, surface

    init(id: String, builtIn: Bool) {
        guard builtIn else { self = .surface; return }
        switch id {
        case "confetti", "petal-breeze": self = .particles
        case "burn", "dust", "ripple-vanish": self = .hybrid
        default: self = .surface
        }
    }

    func requiresCapture(_ event: WindowEvent, precise: Bool, lightweight: Bool) -> Bool {
        guard !lightweight else { return false }
        switch self {
        case .particles: return false
        case .hybrid: return precise && (event == .close || event == .quit)
        case .surface: return true
        }
    }

    enum Reason: Equatable {
        case particles, forced, unavailable, late, stale, noAccess, unstaged
        var label: String {
            switch self {
            case .particles: T("Particles only · no capture", "纯粒子 · 免截图")
            case .forced: T("Lightweight mode", "已开启轻量模式")
            case .unavailable: T("No frame available", "截图未就绪")
            case .late: T("Window already gone", "窗口已消失，避免画面闪回")
            case .stale: T("Snapshot expired", "截图已过期")
            case .noAccess: T("No screen capture access", "未授权屏幕录制")
            case .unstaged: T("Started without a staged frame", "未预置首帧，直接播放")
            }
        }
    }

    /// Called only when there is no visible, matching staged frame. Do not
    /// restart a full-window fade after the desktop has been exposed.
    func fallback(forced: Bool, permitted: Bool, snapshotAge: TimeInterval?,
                  elapsed: TimeInterval, ageLimit: TimeInterval = 1) -> Reason? {
        if self == .particles { return .particles }
        if forced { return .forced }
        if !permitted { return .noAccess }
        guard let age = snapshotAge else { return .unavailable }
        guard age.isFinite, age >= 0, age < (self == .surface ? min(ageLimit, 5.5) : 1) else { return .stale }
        guard elapsed.isFinite, elapsed >= 0, elapsed < 0.045 else { return .late }
        return self == .hybrid ? .unstaged : nil
    }
}

extension Effect {
    var exitStyle: ExitStyle { ExitStyle(id: id, builtIn: isBuiltIn) }
    func needsWindowImage(_ event: WindowEvent, lightweight: Bool, precise: Bool = true) -> Bool {
        event == .open ? meta.samplesTexture : exitStyle.requiresCapture(event, precise: precise, lightweight: lightweight)
    }
}
