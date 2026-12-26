import SwiftUI

struct UpdatePane: View {
    @ObservedObject private var updater = UpdateChecker.shared
    @ObservedObject private var library = EffectLibrary.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Software Updates", "软件更新"),
                                subtitle: T("Only signed Folio releases can replace this app.",
                                            "仅安装同一证书签名的新版，启动失败时自动回滚。")) {
                Button(action: updater.showBackups) {
                    Label(T("Backups", "查看备份"), systemImage: "clock.arrow.circlepath")
                }.controlSize(.small)
            }
            StudioCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        FolioEmblemView(size: 37)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Folio \(updater.currentVersion)").font(.headline).foregroundStyle(Studio.ink)
                            status.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        controls
                    }
                    if let notes = updater.notes {
                        Text(verbatim: notes).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.gearshape").foregroundStyle(Studio.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(T("Shared update folder", "共享更新文件夹")).font(.callout.weight(.medium))
                            if let folder = updater.folder {
                                Text(folder.path).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).help(folder.path)
                            } else {
                                Text(T("One release ZIP for all your Macs.", "将新版 ZIP 放在同一个目录，供多台 Mac 检查更新。"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        Button(updater.folder == nil ? T("Choose…", "选择文件夹…") : T("Change…", "更改…")) {
                            updater.choose(folder: true)
                        }.disabled(updater.pending != nil)
                        if updater.folder != nil {
                            Button(action: updater.disconnect) {
                                Image(systemName: "xmark.circle")
                            }.buttonStyle(.plain).help(T("Forget this folder", "取消关联，保留文件"))
                        }
                    }.disabled(updater.busy).controlSize(.small)
                    if updater.folder != nil {
                        HStack(spacing: 16) {
                            Toggle(T("At launch", "启动时检查"), isOn: $updater.checkOnLaunch)
                            Toggle(T("Every 24 hours", "每 24 小时检查"), isOn: $updater.periodic)
                            Spacer()
                            Text(T("Confirm before installing", "安装前由我确认")).foregroundStyle(.secondary)
                        }.toggleStyle(.switch).controlSize(.small).font(.caption).disabled(updater.busy)
                        HStack {
                            if let last = updater.lastFolderCheck {
                                Text(T("Last success  ", "上次检查成功  ") + last.formatted(date: .abbreviated, time: .shortened))
                            }
                            Spacer(minLength: 2)
                            if let next = updater.nextFolderCheck {
                                Text(T("Next check  ", "下次检查  ") + next.formatted(date: .abbreviated, time: .shortened))
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        if let last = updater.lastResult { Text(last).lineLimit(2).help(last) }
                        Spacer(minLength: 0)
                        Button(T("Check GitHub", "检查 GitHub 发行版"), action: updater.checkGitHub)
                            .buttonStyle(.link).disabled(updater.busy || updater.pending != nil)
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            if !updater.history.isEmpty { history }
            if !library.overrides.isEmpty { sources }
        }.onAppear { updater.refreshHistory() }
    }

    private var history: some View {
        StudioCard(padding: 12) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    Text(T("The three most recent managed backups are kept. Restoring the app preserves current preferences. Import Settings.json separately if needed.",
                           "保留最近三份托管备份。恢复程序时保留当前设置，需要时可另行导入备份中的 Settings.json。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(updater.history) { entry in
                        HStack {
                            Text("\(entry.release.version) → \(entry.installed.version)").font(.callout.monospacedDigit())
                            Text(entry.date.formatted(date: .numeric, time: .shortened)).foregroundStyle(.secondary).font(.caption)
                            Spacer()
                            if entry.release.build >= 10300 &&
                                AppVersion.compare(entry.release.version, updater.currentVersion) == .orderedAscending {
                                Button(T("Verify for Restore…", "校验并准备恢复…")) { updater.restore(entry) }
                                    .controlSize(.small).disabled(updater.busy || updater.pending != nil)
                            }
                        }
                    }
                }.padding(.top, 8)
            } label: {
                Label(T("Version history", "版本历史与恢复"), systemImage: "clock.arrow.circlepath")
                    .font(.callout.weight(.medium))
            }
        }
    }

    @ViewBuilder private var status: some View {
        if updater.monitoring {
            Text(T("Verifying startup…", "正在验证启动稳定性…"))
        } else if let message = updater.message {
            Text(message)
        } else if let plan = updater.pending {
            Label(plan.restoreID == nil
                  ? T("Verified \(plan.new.version) · Ready to install", "已验证 \(plan.new.version) · 安装前自动备份")
                  : T("Restore \(plan.new.version) · Keep current settings", "即将恢复 \(plan.new.version) · 保留当前设置"),
                  systemImage: "checkmark.shield.fill").foregroundStyle(Studio.accent)
        } else {
            switch updater.state {
            case .idle: Text(T("Select a ZIP or an app from a mounted DMG.", "可选择 ZIP 或已挂载 DMG 内的 Folio.app。"))
            case .checking: Text(T("Checking GitHub Releases…", "正在检查 GitHub 发行版…"))
            case .failed(let message): Text(message).foregroundStyle(.orange)
            case .upToDate(let latest, _): Text(T("GitHub version \(latest) is not newer.", "GitHub 最新版为 \(latest)，无可用更新。"))
            case .updateAvailable(let info):
                Text(T("GitHub \(info.version) · Select the downloaded package for verification.",
                       "GitHub 有 \(info.version) 版，下载后请先选择更新包校验签名。"))
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if updater.busy {
            ProgressView().controlSize(.small)
        } else if updater.pending != nil {
            Button(T("Cancel", "取消"), action: updater.discard).controlSize(.small)
            Button(updater.pending?.restoreID == nil ? T("Install & Restart", "安装并重新启动")
                   : T("Restore & Restart", "恢复并重新启动"), action: updater.install)
                .buttonStyle(.borderedProminent).tint(Studio.accent)
        } else {
            HStack(spacing: 8) {
                if let release = updater.availableRelease {
                    Button(T("Download", "下载")) { updater.openDownload(release) }
                }
                Button(T("Select Update…", "选择更新包…")) { updater.choose(folder: false) }
                if updater.folder != nil {
                    Button(T("Check Folder", "检查更新"), action: updater.checkForUpdates)
                        .buttonStyle(.borderedProminent).tint(Studio.accent)
                }
            }.controlSize(.small)
        }
    }

    @State private var expanded = false
    private var sources: some View {
        StudioCard(padding: 12) {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(T("Auto follows unedited release copies and keeps your edits. Switching never removes a file.",
                           "自动模式让未修改的旧副本跟随内置更新，编辑过的文件仍优先使用。切换来源会保留原文件。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(library.overrides) { match in
                        HStack {
                            Text(match.id).font(.callout.monospaced()).lineLimit(1)
                            Text(reason(match.source)).foregroundStyle(.secondary).font(.caption)
                            Spacer()
                            Picker("", selection: Binding(get: { match.choice }, set: { library.selectSource($0, for: match.id) })) {
                                Text(T("Auto", "自动")).tag(EffectOverride.Choice.automatic)
                                Text(T("Bundled", "内置版")).tag(EffectOverride.Choice.builtIn)
                                Text(T("My file", "我的文件")).tag(EffectOverride.Choice.mine)
                            }.labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 194)
                        }
                    }
                }.padding(.top, 8)
            } label: {
                Label(T("Matching effect files · \(library.overrides.count)", "同名特效来源 · \(library.overrides.count)"),
                      systemImage: "square.on.square").font(.callout.weight(.medium))
            }
        }
    }

    private func reason(_ source: EffectOverride.Source) -> String {
        switch source {
        case .same: return T("Identical", "内容相同")
        case .previousRelease: return T("Previous release", "旧版原件")
        case .custom: return T("Customized", "自定义")
        }
    }
}
