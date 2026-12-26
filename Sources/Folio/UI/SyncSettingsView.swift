import SwiftUI

struct SyncSettingsView: View {
    @ObservedObject private var sync = FolderSync.shared
    @ObservedObject private var updater = UpdateChecker.shared
    private var sending: Bool { sync.role == .send }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Sync across Macs", "多台 Mac 同步"),
                subtitle: T("Choose one Mac to send. The others receive from the same trusted folder.",
                            "选择一台主力 Mac 发送，其他 Mac 从同一个可信共享文件夹接收。")) {
                Button(T("Backups", "查看备份"), action: sync.showBackups).controlSize(.small)
            }
            StudioCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "folder").foregroundStyle(Studio.accent)
                        Text(sync.folder?.path ?? T("No folder selected", "尚未选择共享文件夹"))
                            .lineLimit(1).truncationMode(.middle).font(.callout)
                            .help(sync.folder?.path ?? "")
                        Spacer(minLength: 4)
                        Button(sync.folder == nil ? T("Choose…", "选择文件夹…") : T("Change…", "更改…"), action: choose)
                        if sync.folder != nil {
                            Button {
                                sync.configure(folder: nil, role: sync.role, parts: sync.parts)
                            } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.plain).help(T("Disconnect, keep files", "取消关联，保留文件"))
                        }
                    }.controlSize(.small)
                    Picker(T("This Mac", "本机角色"), selection: Binding(get: { sync.role }, set: {
                        sync.configure(folder: sync.folder, role: $0, parts: sync.parts)
                    })) {
                        Text(T("Send from this Mac", "从本机发送")).tag(FolderSync.Role.send)
                        Text(T("Receive on this Mac", "在本机接收")).tag(FolderSync.Role.receive)
                    }.pickerStyle(.segmented)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
                              alignment: .leading, spacing: 10) {
                        ForEach(SharedPart.allCases) { part in
                            Toggle(part.title, isOn: binding(for: part))
                        }
                    }.toggleStyle(.checkbox).font(.callout)
                    Text(T("Profiles include app rules. New or changed .metal files require confirmation. Permissions, scenes and performance stay local.",
                           "完整方案内含应用规则。接收新增或改动的 .metal 文件需确认。权限、场景和性能设置仅限本机。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    HStack {
                        Toggle(T("Automatic sync", "自动同步"),
                               isOn: Binding(get: { sync.automatic }, set: sync.setAutomatic))
                            .toggleStyle(.switch).controlSize(.small).disabled(sync.last == nil)
                        Spacer(minLength: 6)
                        if sync.busy { ProgressView().controlSize(.small) }
                        Button(sending ? T("Send now…", "立即发送…") : T("Receive now…", "立即接收…")) {
                            sync.transfer()
                        }.buttonStyle(.borderedProminent).tint(Studio.accent)
                            .disabled(sync.folder == nil || sync.parts.isEmpty || updater.monitoring || updater.installing)
                    }
                    if let message = sync.message {
                        Label(message, systemImage: sync.failed ? "exclamationmark.triangle" : "info.circle")
                            .foregroundStyle(sync.failed ? Color.orange : Studio.accent)
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    if let last = sync.last {
                        Text(T("Last transfer  ", "最近一次传输  ") + last.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(T("Transfer once to enable automatic sync. Changing the selection turns it off.",
                               "手动传输成功后可开启自动同步。更改目录、角色或项目后需重新确认。"))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.disabled(sync.busy)
            }
        }
    }

    private func binding(for part: SharedPart) -> Binding<Bool> {
        Binding(get: { sync.parts.contains(part) }, set: { included in
            var parts = sync.parts
            if included { parts.insert(part) } else { parts.remove(part) }
            sync.configure(folder: sync.folder, role: sync.role, parts: parts)
        })
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = sync.folder
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        sync.configure(folder: folder, role: sync.role, parts: sync.parts)
    }
}
