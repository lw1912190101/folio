import SwiftUI
import UniformTypeIdentifiers

struct SceneSettingsView: View {
    @ObservedObject private var controller = SceneController.shared
    @State private var expanded = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Smart scenes", "智能场景"),
                subtitle: T("Each rule is local. Pause overrides animation, and battery takes priority over refresh rate.",
                            "只在本机生效。暂停优先，使用电池时优先节能。"))
            StudioCard {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(MotionScene.allCases) { scene in
                            Divider()
                            StudioToggleRow(symbol: scene.symbol, title: scene.title, detail: scene.detail,
                                isOn: Binding(get: { controller.preferences.enabled.contains(scene) }, set: { enabled in
                                    if enabled { controller.preferences.enabled.insert(scene) }
                                    else { controller.preferences.enabled.remove(scene) }
                                }))
                            if scene.acceptsApps && controller.preferences.enabled.contains(scene) {
                                appList(scene).padding(.leading, 35)
                            }
                        }
                        if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                        Text(T("Sharing detection uses display mirroring and app activity. For meetings in a browser, use Pause for Sharing in the menu bar.",
                               "共享识别基于镜像显示和应用活动，无法精确判断每次会议的起止。在浏览器中开会时可使用菜单栏的「共享演示时暂停」。"))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(.top, 8)
                } label: {
                    HStack {
                        Label(controller.current.title, systemImage: controller.current.pauseEffects ? "pause.circle.fill" : "sparkles")
                            .foregroundStyle(Studio.accent).font(.callout.weight(.medium))
                        Spacer()
                        let count = controller.preferences.enabled.count
                        Text(T("\(count) of 6 enabled", "已启用 \(count) / 6")).foregroundStyle(.secondary).font(.caption)
                    }.padding(.trailing, 6)
                }
            }
        }
    }
    private func appList(_ scene: MotionScene) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach((controller.preferences.apps[scene] ?? []).sorted(), id: \.self) { id in
                HStack {
                    Text(id).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { controller.preferences.apps[scene]?.remove(id) } label: {
                        Image(systemName: "minus.circle")
                    }.buttonStyle(.plain).help(T("Remove", "移除"))
                }
            }
            Button {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.applicationBundle]
                panel.allowsMultipleSelection = true
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                guard panel.runModal() == .OK else { return }
                var prefs = controller.preferences
                for url in panel.urls {
                    guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else {
                        error = T("Choose another installed app.", "请选择其他已安装的应用。")
                        return
                    }
                    prefs.apps[scene, default: []].insert(id)
                }
                guard prefs.valid else { error = T("Check the app list.", "请检查应用列表。"); return }
                controller.preferences = prefs
                error = nil
            } label: { Label(T("Add apps…", "添加应用…"), systemImage: "plus") }.controlSize(.small)
        }
    }
}
