import AppKit
import Combine
import CryptoKit

/// One source, multiple followers. Enabling automatic transfers requires a
/// completed manual transfer for this exact folder, role and field selection.
@MainActor final class FolderSync: ObservableObject {
    static let shared = FolderSync()
    enum Role: String, Codable { case send, receive }
    private let defaults: UserDefaults
    private let settings: Settings
    private let effectsDirectory: URL
    private var fallback: Timer?
    private(set) var applying = false
    private let sender: UUID
    private var subscriptions = Set<AnyCancellable>()
    private var watch: DispatchSourceFileSystemObject?
    private var scheduled: DispatchWorkItem?
    private var repeatAfter = false
    private var retry = false
    private let ledger: URL
    private let backups: URL

    @Published private(set) var folder: URL?
    @Published private(set) var role: Role
    @Published private(set) var parts: Set<SharedPart>
    @Published private(set) var automatic: Bool
    @Published private(set) var busy = false
    @Published private(set) var last: Date?
    @Published private(set) var message: String?
    @Published private(set) var failed = false

    struct State: Codable {
        let folder: String
        let role: Role
        let parts: Set<SharedPart>
        let revision: UUID
        let sender: UUID
        let signature: String
        let local: SharedMotionDocument
        let date: Date
        func matches(_ dir: URL, _ selected: Set<SharedPart>, _ mode: Role) -> Bool {
            dir.standardizedFileURL.path == folder && parts == selected && role == mode
        }
    }

    init(defaults: UserDefaults = .standard, settings: Settings = .shared,
         root: URL = Paths.support, effects: URL = Paths.userEffects) {
        self.defaults = defaults
        self.settings = settings
        effectsDirectory = effects
        ledger = root.appendingPathComponent("SyncState.json")
        backups = root.appendingPathComponent("SyncBackups", isDirectory: true)
        folder = defaults.url(forKey: "motionSyncFolder")
        role = Role(rawValue: defaults.string(forKey: "motionSyncRole") ?? "") ?? .receive
        parts = defaults.stringArray(forKey: "motionSyncParts").map { Set($0.compactMap(SharedPart.init)) } ?? SharedPart.basic
        sender = UUID(uuidString: defaults.string(forKey: "motionSyncSender") ?? "") ?? UUID()
        automatic = defaults.bool(forKey: "motionSyncAuto")
        last = defaults.object(forKey: "motionSyncLast") as? Date
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        let s = settings
        Publishers.MergeMany([
            s.$assignments.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$eventSpeeds.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$speed.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$shuffleExcluded.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$effectParameters.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$appOverrides.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$excludedApps.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$passThroughApps.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            s.$profiles.dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]).sink { [weak self] _ in
            guard let self, self.role == .send && self.automatic else { return }
            self.queue()
        }.store(in: &subscriptions)
        EffectLibrary.shared.objectWillChange.sink { [weak self] _ in
            guard let self, self.role == .send, self.automatic, self.parts.contains(.shaders) else { return }
            self.queue()
        }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.listen()
                self?.queue()
            }.store(in: &subscriptions)
        UpdateChecker.shared.$monitoring.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] monitoring in
                if !monitoring { self?.listen(); self?.queue() }
            }.store(in: &subscriptions)
    }

    func configure(folder: URL?, role: Role, parts: Set<SharedPart>) {
        guard !busy else { return }
        setAutomatic(false)
        self.folder = folder
        self.role = role
        self.parts = parts
        defaults.set(folder, forKey: "motionSyncFolder")
        defaults.set(role.rawValue, forKey: "motionSyncRole")
        defaults.set(parts.map(\.rawValue), forKey: "motionSyncParts")
        last = nil
        defaults.removeObject(forKey: "motionSyncLast")
        try? FileManager.default.removeItem(at: ledger)
        message = nil
        failed = false
    }

    func setAutomatic(_ enabled: Bool) {
        guard !busy else { return }
        automatic = enabled && folder != nil && last != nil && !parts.isEmpty
        defaults.set(automatic, forKey: "motionSyncAuto")
        scheduled?.cancel()
        scheduled = nil
        listen()
        if automatic { queue() }
    }

    func showBackups() {
        try? FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(backups)
    }

    private func listen() {
        watch?.cancel()
        watch = nil
        fallback?.invalidate()
        fallback = nil
        guard automatic, let folder, role == .receive || parts.contains(.shaders) else { return }
        // File providers may coalesce or omit directory notifications.
        let timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.watch == nil { self.listen() }
                self.queue()
            }
        }
        timer.tolerance = 30
        fallback = timer
        let path = (role == .send ? effectsDirectory : folder).path
        Task { [weak self] in
            let fd = await Task.detached(priority: .utility) { open(path, O_EVTONLY | O_DIRECTORY) }.value
            guard fd >= 0 else { return }
            guard let self, self.automatic, self.folder == folder, self.watch == nil,
                  (self.role == .send ? effectsDirectory : folder).path == path else { close(fd); return }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend, .attrib], queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                guard let self else { return }
                if let event = self.watch?.data, !event.isDisjoint(with: [.delete, .rename]) { self.listen() }
                self.queue()
            }
            watch = source
            source.resume()
        }
    }

    private func queue(delay: TimeInterval = 2) {
        guard automatic, folder != nil else { return }
        if busy { repeatAfter = true; return }
        scheduled?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.automatic else { return }
            self.transfer(manual: false)
        }
        scheduled = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    func transfer(manual: Bool = true) {
        guard !busy, manual || automatic, let folder, !parts.isEmpty else { return }
        guard !UpdateChecker.shared.installing && !UpdateChecker.shared.monitoring else { queue(delay: 20); return }
        if role == .receive && ShaderEditingGuard.shared.editingID != nil {
            message = T("Close the shader editor before receiving.", "请先关闭着色器编辑器再接收。")
            queue(delay: 45)
            return
        }
        scheduled?.cancel()
        busy = true
        failed = false
        message = T("Comparing files…", "正在比较配置…")
        let selected = parts, role = role, effects = effectsDirectory, ledger = ledger
        let snapshot = SharedMotionDocument(sender: sender, settings: settings, parts: selected, defaults: defaults)
        let root = backups
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        Task {
            defer {
                busy = false
                if repeatAfter { repeatAfter = false; queue() }
            }
            do {
                let (local, remote, previous, signature) = try await Task.detached(priority: .utility) {
                    var local = snapshot
                    try local.addFiles(in: effects)
                    let (remote, signature) = try SharedMotionDocument.readWithDigest(folder)
                    let previous = (try? SharedMotionDocument.readBytes(ledger, limit: SharedMotionDocument.limit * 2)).flatMap { try? JSONDecoder().decode(State.self, from: $0) }
                    return (local, remote, previous, signature)
                }.value
                let prior = previous.flatMap { $0.matches(folder, selected, role) ? $0 : nil }
                if !manual && prior == nil { throw SyncFailure.review }
                let state: State
                if role == .send {
                    if !manual && (remote?.sender != sender || remote?.revision != prior?.revision || signature != prior?.signature) {
                        throw SyncFailure.conflict
                    }
                    if !manual && remote?.sameContent(as: local) == true {
                        retry = false
                        message = T("Up to date.", "配置已同步。")
                        return
                    }
                    if manual && !confirm(local, replacing: remote != nil) { message = nil; return }
                    defaults.set(sender.uuidString, forKey: "motionSyncSender")
                    let resultingDigest = try await Task.detached(priority: .utility) {
                        try local.publish(to: folder, replacing: remote)
                        let (written, digest) = try SharedMotionDocument.readWithDigest(folder)
                        guard written == local else { throw SyncFailure.conflict }
                        return digest
                    }.value
                    state = State(folder: folder.standardizedFileURL.path, role: role, parts: selected,
                                  revision: local.revision, sender: local.sender, signature: resultingDigest, local: local, date: Date())
                    let sent = state
                    try await Task.detached(priority: .utility) {
                        try JSONEncoder().encode(sent).write(to: ledger, options: .atomic)
                    }.value
                } else {
                    guard let remote else { throw SyncFailure.missing }
                    let common = selected.intersection(remote.included)
                    guard !common.isEmpty else { throw SyncFailure.selection }
                    if !manual {
                        guard remote.sender == prior?.sender else { throw SyncFailure.review }
                        if remote.revision == prior?.revision {
                            guard signature == prior?.signature else { throw SyncFailure.conflict }
                            retry = false
                            message = T("Up to date.", "配置已同步。")
                            return
                        }
                        guard prior?.local.sameContent(as: local) == true else { throw SyncFailure.localChanges }
                    }
                    let changed = common.contains(.shaders) ? remote.changedFiles(over: local) : [:]
                    let sourceChanged = common.contains(.shaders) && (remote.shaders ?? [:]).keys.contains { name in
                        let id = String(name.dropLast(6))
                        return remote.choices?[id] != local.choices?[id]
                    }
                    if !manual && (!changed.isEmpty || sourceChanged) { throw SyncFailure.review }
                    let merged = try await Task.detached(priority: .utility) {
                        try local.receiving(remote, parts: common)
                    }.value
                    if manual && !confirm(remote, replacing: true, files: Array(changed.keys)) { message = nil; return }
                    for (name, source) in changed {
                        let ok: Bool = await withCheckedContinuation { continuation in
                            EffectLibrary.shared.compileDetached(source: source, fileName: name) {
                                continuation.resume(returning: $0.pipeline != nil)
                            }
                        }
                        guard ok else { throw SyncFailure.shader(name) }
                    }
                    @MainActor func unchanged() -> Bool {
                        let current = SharedMotionDocument(sender: sender, settings: settings, parts: selected, defaults: defaults)
                        return ShaderEditingGuard.shared.editingID == nil && !UpdateChecker.shared.installing &&
                            current.sameContent(as: snapshot)
                    }
                    guard unchanged() else { throw SyncFailure.localChanges }
                    let savedSettings = try settings.backupData()
                    applying = true
                    defer { applying = false }
                    state = State(folder: folder.standardizedFileURL.path, role: role, parts: selected,
                                  revision: remote.revision, sender: remote.sender, signature: signature, local: merged, date: Date())
                    let proposed = state
                    let transaction = SyncTransaction(ledger: ledger, effects: effects, merged: merged, local: local)
                    try await Task.detached(priority: .utility) {
                        guard try SharedMotionDocument.readWithDigest(folder).1 == signature else { throw SyncFailure.conflict }
                        try transaction.stage(state: JSONEncoder().encode(proposed), settings: savedSettings,
                                              backup: dir, saveSources: manual && common.contains(.shaders))
                    }.value
                    do {
                        try await Task.detached(priority: .utility) {
                            try transaction.checkFiles()
                            guard try SharedMotionDocument.readWithDigest(folder).1 == signature else { throw SyncFailure.conflict }
                        }.value
                        guard unchanged() else { throw SyncFailure.localChanges }
                        try transaction.commit()
                    } catch {
                        await Task.detached(priority: .utility) { transaction.undo() }.value
                        throw error
                    }
                    if sourceChanged || !changed.isEmpty {
                        for name in (remote.shaders ?? [:]).keys {
                            let id = String(name.dropLast(6))
                            let choice = remote.choices?[id].flatMap(EffectOverride.Choice.init(rawValue:)) ?? .automatic
                            EffectOverride.set(choice, id: id, defaults: defaults)
                        }
                        EffectLibrary.shared.rescan()
                    }
                    remote.apply(to: settings, parts: common)
                    if !manual {
                        await Task.detached(priority: .utility) {
                            Self.rotateBackups(savedSettings, in: root, newest: dir)
                        }.value
                    }
                }
                last = state.date
                defaults.set(state.date, forKey: "motionSyncLast")
                message = role == .send ? T("Sent to folder.", "已发送到共享目录。") : T("Applied. Previous settings backed up.", "已接收，原配置已备份。")
                retry = false
            } catch {
                failed = true
                message = error.localizedDescription
                if !manual && !retry {
                    retry = true
                    queueRetry()
                }
            }
        }
    }

    private func queueRetry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.queue() }
    }

    /// Only rotate unchanged automatic settings snapshots. Manual imports,
    /// custom files and backups edited by the user are never eligible.
    nonisolated static func rotateBackups(_ data: Data, in folder: URL, newest: URL) {
        let fm = FileManager.default
        let marker = ".automatic"
        let fingerprint = Data(SHA256.hash(data: data))
        do {
            try fingerprint.write(to: newest.appendingPathComponent(marker), options: .withoutOverwriting)
            let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .isSymbolicLinkKey])
                .compactMap { url -> (URL, Date)? in
                    guard UUID(uuidString: url.lastPathComponent) != nil, url.lastPathComponent != newest.lastPathComponent,
                          let info = try? url.resourceValues(forKeys: [.creationDateKey, .isSymbolicLinkKey]),
                          info.isSymbolicLink != true, let date = info.creationDate,
                          fm.fileExists(atPath: url.appendingPathComponent(marker).path) else { return nil }
                    return (url, date)
                }.sorted { $0.1 > $1.1 }
            for (url, _) in entries.dropFirst(9) {
                let file = url.appendingPathComponent("Settings.json")
                let flag = url.appendingPathComponent(marker)
                guard let files = try? fm.contentsOfDirectory(atPath: url.path), Set(files) == [marker, "Settings.json"],
                      let bytes = try? SharedMotionDocument.readBytes(file, limit: SharedMotionDocument.limit),
                      let hash = try? SharedMotionDocument.readBytes(flag, limit: 32),
                      hash == Data(SHA256.hash(data: bytes)) else { continue }
                try fm.removeItem(at: file)
                try fm.removeItem(at: flag)
                _ = rmdir(url.path)
            }
        } catch { /* Cleanup is best-effort. Never discard a transfer. */ }
    }

    private func confirm(_ doc: SharedMotionDocument, replacing: Bool, files: [String] = []) -> Bool {
        let alert = NSAlert()
        let summary = SharedPart.allCases.filter { parts.contains($0) && doc.included.contains($0) }
            .map(\.title).joined(separator: " · ")
        alert.messageText = role == .send
            ? (replacing ? T("Replace the shared settings?", "替换共享目录中的配置？") : T("Send these settings?", "发送所选配置？"))
            : T("Apply to this Mac?", "应用到这台 Mac？")
        let extra = files.isEmpty ? "" : "\n\n" + T("New or changed files", "新增或替换以下文件") + "\n" +
            files.sorted().prefix(8).joined(separator: "\n") + (files.count > 8 ? "\n…" : "")
        let note = role == .send ? T("Only use a trusted folder.", "请确认目录仅与可信设备共享。")
            : T("Selected settings will be replaced after backup. Only accept files you trust.",
                "备份后会覆盖所选项目，未选项目保持原样。请仅接收可信来源的文件。")
        alert.informativeText = (folder?.path ?? "") + "\n\n" + summary + extra + "\n\n" + note
        alert.addButton(withTitle: role == .send ? T("Send", "确认发送") : T("Apply", "确认接收"))
        alert.addButton(withTitle: T("Cancel", "取消"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
