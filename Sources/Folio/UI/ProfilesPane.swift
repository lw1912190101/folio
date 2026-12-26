import SwiftUI

struct ProfilesPane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var name = ""
    @State private var rename: UUID?
    @State private var selection: MotionProfile?
    @State private var deleting = false
    @State private var message: String?
    @State private var undo: MotionValues?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(SettingsTab.profiles.title).font(Studio.heading).foregroundStyle(Studio.ink)
                VStack(alignment: .leading, spacing: 12) {
                    StudioSectionHeader(T("My profiles", "我的方案"),
                        subtitle: T("Keep speed, assignments, shuffle pool, parameters and app rules together.",
                                    "保存倍速、动效分配、随机池、参数和应用规则，随时从菜单栏切换。"))
                    StudioCard {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                TextField(T("Profile name", "方案名称"), text: $name)
                                    .textFieldStyle(.roundedBorder).onSubmit(save)
                                if rename != nil {
                                    Button(T("Cancel", "取消")) { rename = nil; name = "" }
                                }
                                Button(rename == nil ? T("Save current", "保存当前方案") : T("Rename", "确认改名"), action: save)
                                    .buttonStyle(.borderedProminent).tint(Studio.accent)
                                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            if let message {
                                HStack {
                                    Text(message).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    if let undo {
                                        Button(T("Undo switch", "撤销切换")) {
                                            undo.apply(to: settings)
                                            self.undo = nil
                                            self.message = nil
                                        }.buttonStyle(.link).font(.caption)
                                    }
                                }
                            }
                            if settings.profiles.isEmpty {
                                Text(T("Save your current setup as “Daily” to get started.",
                                       "可以先把正在使用的配置保存为「我的日常」。"))
                                    .font(.callout).foregroundStyle(.secondary)
                            } else {
                                Text(T("Speed · Open · Close · Quit · Minimize", "倍速 · 打开 · 关闭 · 退出 · 最小化"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            let active = MotionValues(settings)
                            ForEach(settings.profiles) { profile in
                                Divider()
                                HStack(spacing: 12) {
                                    Image(systemName: profile.values == active ? "checkmark.circle.fill" : "bookmark")
                                        .foregroundStyle(Studio.accent)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(profile.name).font(.callout.weight(.semibold)).lineLimit(1)
                                        Text(profile.summary).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(2).help(profile.summary)
                                    }
                                    Spacer(minLength: 4)
                                    Button(profile.values == active ? T("Current", "当前") : T("Apply", "应用")) {
                                        undo = MotionValues(settings)
                                        profile.values.apply(to: settings)
                                        message = T("Applied \(profile.name)", "已应用「\(profile.name)」")
                                    }.disabled(profile.values == active).controlSize(.small)
                                    Menu {
                                        Button(T("Rename…", "重命名…")) { rename = profile.id; name = profile.name }
                                        Button(T("Replace with current…", "用当前配置覆盖…")) {
                                            deleting = false; selection = profile
                                        }
                                        Divider()
                                        Button(T("Delete…", "删除…"), role: .destructive) { deleting = true; selection = profile }
                                    } label: { Image(systemName: "ellipsis.circle") }
                                        .menuStyle(.borderlessButton).fixedSize()
                                        .accessibilityLabel(T("Manage", "管理") + profile.name)
                                }
                            }
                        }
                    }
                }
                SyncSettingsView()
            }
            .padding(.horizontal, 28).padding(.vertical, 18)
        }
        .alert(item: $selection) { item in
            Alert(title: Text(deleting ? T("Delete “\(item.name)”?", "删除「\(item.name)」？")
                                      : T("Replace “\(item.name)”?", "用当前配置覆盖「\(item.name)」？")),
                  primaryButton: .destructive(Text(deleting ? T("Delete", "删除") : T("Replace", "覆盖"))) {
                      guard let i = settings.profiles.firstIndex(where: { $0.id == item.id }) else { return }
                      if deleting { settings.profiles.remove(at: i) }
                      else { settings.profiles[i].values = MotionValues(settings) }
                      if rename == item.id { rename = nil; name = "" }
                      message = nil; undo = nil
                  }, secondaryButton: .cancel())
        }
    }

    private func save() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var items = settings.profiles
        if let rename, let index = items.firstIndex(where: { $0.id == rename }) {
            items[index].name = clean
        } else {
            items.append(MotionProfile(name: clean, settings: settings))
        }
        guard MotionProfile.valid(items) else {
            message = T("Use a unique name of 1–40 characters. Up to 50 profiles.",
                        "名称需唯一且为 1 至 40 个字符，最多可保存 50 套方案。")
            return
        }
        settings.profiles = items
        name = ""; rename = nil; undo = nil
        message = T("Saved “\(clean)”", "已保存「\(clean)」")
    }
}
