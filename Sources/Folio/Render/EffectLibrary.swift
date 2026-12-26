import AppKit
import Combine
import CoreServices
import CryptoKit
import Metal

/// Metadata parsed from the `// @key value` header of an effect file.
struct EffectMeta {
    var name: String
    var nameZh: String?
    var author: String?
    var description: String?
    var descriptionZh: String?
    var duration: Double = 0.7
    /// Extra canvas around the window, in points. nil = the whole screen.
    var padding: CGFloat? = 160
    var events: Set<WindowEvent> = [.close, .quit, .minimize]
    /// Oldest Folio version the effect works with (`@requires 1.0`).
    var requires: String?
    /// Whether the shader actually samples `tex` (built-in open shaders don't, enabling 0 ms open playback).
    var samplesTexture: Bool = true
    /// Only for authoring and pixel validation. Trust decisions depend on
    /// the bundled origin and ID, never on claims in shader source.
    enum DeclaredExit: String { case independent, hybrid }
    var declaredExit: DeclaredExit?
    var parameters: [EffectParameter] = []

    var displayName: String { Lang.isChinese ? (nameZh ?? name) : name }
    var displayDescription: String? { Lang.isChinese ? (descriptionZh ?? description) : description }

    static func parse(source: String, fallbackName: String) -> EffectMeta {
        var m = EffectMeta(name: fallbackName)
        for raw in source.split(separator: "\n", omittingEmptySubsequences: false).prefix(60) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("//") else {
                if line.isEmpty { continue } else { break }
            }
            let body = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("@") else { continue }
            let parts = body.dropFirst().split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let key = parts.first.map(String.init) else { continue }
            let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            switch key.lowercased() {
            case "name": m.name = value
            case "name.zh": m.nameZh = value
            case "author": m.author = value
            case "description": m.description = value
            case "description.zh": m.descriptionZh = value
            case "duration": if let v = Double(value) { m.duration = min(max(v, 0.15), 6) }
            case "padding":
                if value.lowercased() == "screen" { m.padding = nil }
                else if let v = Double(value) { m.padding = CGFloat(min(max(v, 0), 2000)) }
            case "requires": if !value.isEmpty { m.requires = value }
            case "exit": m.declaredExit = DeclaredExit(rawValue: value)
            case "param":
                if m.parameters.count < 4, let parameter = EffectParameter(value),
                   !m.parameters.contains(where: { $0.id == parameter.id }) {
                    m.parameters.append(parameter)
                }
            case "events":
                let set = Set(value.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { WindowEvent(key: String($0)) })
                if !set.isEmpty { m.events = set }
            default: break
            }
        }
        // Detect whether the shader body references window texture sampling (ignoring comments).
        let codeLines = source.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            if let range = line.range(of: "//") { return line[..<range.lowerBound] }
            return line
        }
        let codeOnly = codeLines.joined(separator: "\n")
        m.samplesTexture = codeOnly.contains("sampleWindow") || codeOnly.contains("tex.sample") || codeOnly.contains("tex.read")
        return m
    }
}

/// Where an effect file lives. A user file shadows a built-in one with the same ID.
enum EffectOrigin {
    case user, builtIn
}

/// One loaded effect: its source, metadata and compiled pipeline (or compile error).
final class Effect: Identifiable, ObservableObject {
    let id: String
    let url: URL
    let origin: EffectOrigin
    @Published var meta: EffectMeta
    @Published var pipeline: MTLRenderPipelineState?
    @Published var error: String?
    var modified: Date
    /// Bumped on every successful recompile so previews can restart.
    @Published var revision = 0

    init(id: String, url: URL, origin: EffectOrigin, meta: EffectMeta, modified: Date) {
        self.id = id
        self.url = url
        self.origin = origin
        self.meta = meta
        self.modified = modified
    }

    /// Capture with the pipeline on the main thread before encoding on another queue.
    lazy var monitor = EffectGuard.Monitor(effect: self)
    /// Hash of the source the current pipeline was built from, so the guard blames that version.
    var sourceHash: String?
    /// Scan separately from the compiled pipeline. Synced files can keep an old
    /// timestamp, and a save can trigger FSEvents before its compile completes.
    fileprivate var indexedHash: String?
    /// Monotonic compile request sequence so stale background compiles never overwrite newer results.
    var compileSequence: UInt64 = 0
    /// Switched off by `EffectGuard`; Settings offers to turn it back on.
    @Published var stoppedByGuard = false

    var isReady: Bool { pipeline != nil }
    /// Deferred shaders can be selected before their first compile completes.
    var isSelectable: Bool { isReady || (!stoppedByGuard && error == nil) }
    fileprivate var isCompiling = false
    fileprivate var selectedUntil: TimeInterval = 0
    fileprivate var readyCallbacks: [(Bool) -> Void] = []
    fileprivate weak var library: EffectLibrary?
    private let previews = NSHashTable<AnyObject>.weakObjects()

    /// A card and a popover can show the same shader. Keep it alive until
    /// the last visible preview disappears, without retaining SwiftUI views.
    func display(in preview: AnyObject) {
        previews.add(preview)
        library?.request(self)
    }

    func hide(from preview: AnyObject) {
        previews.remove(preview)
        if previews.allObjects.isEmpty { library?.previewReleased.send() }
    }

    func canEvict(demand: EffectDemand, protected: Set<String>, now: TimeInterval) -> Bool {
        isReady && !isCompiling && readyCallbacks.isEmpty && error == nil && !stoppedByGuard &&
        selectedUntil <= now && !protected.contains(id) && previews.allObjects.isEmpty &&
        demand.priority(id: id, events: meta.events) == .deferred
    }

    fileprivate func finishCompilation(ready: Bool) {
        isCompiling = false
        let callbacks = readyCallbacks
        readyCallbacks.removeAll()
        for callback in callbacks { callback(ready) }
    }
    var isBuiltIn: Bool { origin == .builtIn }
}

/// Effects Folio switched off because their GPU work hung or crawled, remembered by source hash
/// so a hung shader doesn't hang the Mac again on the next launch. Editing the file clears it.
enum EffectGuard {
    private static let key = "disabledEffects"

    /// Three consecutive frames over this threshold stop the effect for this session.
    static let frameLimit: Double = 0.25

    static func hash(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func reason(id: String, source: String) -> String? {
        guard let entry = (UserDefaults.standard.dictionary(forKey: key) as? [String: [String]])?[id],
              entry.count == 2, entry[0] == hash(source) else { return nil }
        return entry[1]
    }

    /// Remembers that this version of the effect hung or faulted the GPU.
    static func remember(id: String, hash: String, reason: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        all[id] = [hash, reason]
        UserDefaults.standard.set(all, forKey: key)
    }

    static func forget(id: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        all[id] = nil
        UserDefaults.standard.set(all, forKey: key)
    }

    /// A fresh monitor belongs to each compiled pipeline. Render queues only touch the monitor,
    /// never the mutable Effect. Healthy frames update their streak on the Metal callback queue.
    final class Monitor {
        private weak var effect: Effect?
        private let lock = NSLock()
        private var slowFrames = 0

        init(effect: Effect) { self.effect = effect }

        func recordFrame(seconds: Double) -> Bool {
            lock.withLock {
                slowFrames = seconds > frameLimit ? slowFrames + 1 : 0
                return slowFrames == 3
            }
        }

        func watch(_ cb: MTLCommandBuffer) {
            cb.addCompletedHandler { [self] cb in
                let seconds = cb.gpuEndTime - cb.gpuStartTime
                let failure: NSError?
                if cb.status == .completed {
                    guard recordFrame(seconds: seconds) else { return }
                    failure = nil
                } else {
                    // Ignore frames lost to another app's GPU crash.
                    guard cb.status == .error, let error = cb.error as NSError?,
                          let raw = UInt(exactly: error.code),
                          let code = MTLCommandBufferError.Code(rawValue: raw),
                          code == .timeout || code == .pageFault else { return }
                    failure = error
                }
                DispatchQueue.main.async { [self] in
                    guard let effect, effect.monitor === self else { return }
                    if let failure {
                        EffectLibrary.shared.disable(effect, persist: true, reason: T(
                            "Folio switched it off: the GPU gave up on it (\(failure.localizedDescription)).",
                            "Folio 已停用它：GPU 处理它时出错（\(failure.localizedDescription)）。"))
                    } else {
                        EffectLibrary.shared.disable(effect, persist: false, reason: T(
                            String(format: "Folio switched it off: frames took %.0f ms on the GPU.", seconds * 1000),
                            String(format: "Folio 已停用它：每帧在 GPU 上要花 %.0f 毫秒。", seconds * 1000)))
                    }
                }
            }
        }
    }

    /// For callers that both capture and encode on the main thread.
    static func watch(_ cb: MTLCommandBuffer, effect: Effect) {
        effect.monitor.watch(cb)
    }
}

/// Loads, compiles and hot-reloads effects from the bundle and the user's Effects folder.
final class EffectLibrary: ObservableObject {
    static let shared = EffectLibrary()

    @Published private(set) var effects: [Effect] = []
    let device: MTLDevice
    private let compileQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "folio.compile"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = max(2, min(ProcessInfo.processInfo.activeProcessorCount - 1, 6))
        return queue
    }()
    private let shaderCache: ShaderCache
    private let preludeLock = NSLock()
    private var prelude: String = ""
    private var stream: FSEventStreamRef?
    private var demandSubscription: AnyCancellable?
    let previewReleased = PassthroughSubject<Void, Never>()
    private var benchmarkCount = 0

    private func currentPrelude() -> String { preludeLock.withLock { prelude } }
    private func setPrelude(_ value: String) { preludeLock.withLock { prelude = value } }

    private let userDirectory: URL?
    private var userEffects: URL { userDirectory ?? Paths.userEffects }

    init(userDirectory: URL? = nil) {
        self.userDirectory = userDirectory
        guard let dev = MTLCreateSystemDefaultDevice() else { fatalError("Metal is not available") }
        device = dev
        shaderCache = ShaderCache(device: dev)
    }

    func effect(id: String) -> Effect? { effects.first { $0.id == id } }

    /// Menus and the picker use metadata, including compatible cold effects.
    /// The window engine continues to accept compiled pipelines only.
    func selectableEffects(for event: WindowEvent, excluding excluded: Set<String> = []) -> [Effect] {
        effects.filter { $0.isSelectable && $0.meta.events.contains(event) && !excluded.contains($0.id) }
    }

    func readyEffects(for event: WindowEvent) -> [Effect] {
        effects.filter { $0.isReady && $0.meta.events.contains(event) }
    }

    /// An empty pool means no animation for this event, in previews and at runtime.
    func shuffleCandidates(for event: WindowEvent, excluding excluded: Set<String>) -> [Effect] {
        readyEffects(for: event).filter { !excluded.contains($0.id) }
    }

    // MARK: Loading

    @Published private(set) var overrides: [EffectOverride] = []

    private func preferredSources() -> [(files: [URL], origin: EffectOrigin)] {
        let users = metalFiles(in: userEffects)
        let matches = EffectOverride.inspect(user: users, bundled: Paths.builtInEffects)
        if matches != overrides { overrides = matches }
        let useBundle = Set(matches.filter(\.usesBuiltIn).map(\.id))
        let active = users.filter { !useBundle.contains($0.deletingPathExtension().lastPathComponent) }
        return [(active, .user), (metalFiles(in: Paths.builtInEffects), .builtIn)]
    }

    func selectSource(_ choice: EffectOverride.Choice, for id: String) {
        EffectOverride.set(choice, id: id)
        rescan()
    }

    /// Keep all metadata available for menus. Only compile assigned effects
    /// and eligible shuffle candidates until a user requests a preview.
    func loadForStartup(full: Bool, settings: Settings = .shared) {
        demandSubscription = nil
        loadAll(demand: full ? nil : EffectDemand(settings: settings))
        // Keep listening after the initial full health check, too. A later
        // studio close can evict dormant pipelines for the rest of this launch.
        demandSubscription = Publishers.CombineLatest4(settings.$enabled, settings.$assignments,
                                                       settings.$appOverrides, settings.$shuffleExcluded)
            .combineLatest(settings.$excludedApps)
            .map { values, ignored in
                EffectDemand(enabled: values.0, assignments: values.1, overrides: values.2,
                             shuffleExcluded: values.3, excludedApps: ignored)
            }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak settings] active in
                // Profile changes publish multiple fields in one transaction.
                // Ignore intermediate combinations of old and new shuffle pools.
                guard let self, let settings, active == EffectDemand(settings: settings) else { return }
                for effect in effects where active.priority(id: effect.id, events: effect.meta.events) != .deferred {
                    request(effect)
                }
            }
    }

    func requestAll() {
        for effect in effects { request(effect) }
    }

    func beginBenchmark() { benchmarkCount += 1 }

    func endBenchmark() {
        benchmarkCount = max(0, benchmarkCount - 1)
        if benchmarkCount == 0 { previewReleased.send() }
    }

    fileprivate func request(_ effect: Effect) {
        guard !effect.isReady, effect.isSelectable, !effect.isCompiling,
              self.effect(id: effect.id) === effect else { return }
        compile(effect)
    }

    /// Menu clicks can arrive during first-time compilation. Join the existing
    /// request and never preview a stale shader if its file is removed meanwhile.
    func whenReady(_ effect: Effect, completion: @escaping (Bool) -> Void) {
        guard self.effect(id: effect.id) === effect, effect.isSelectable else { completion(false); return }
        // The menu schedules playback just after it closes.
        let deliver: (Bool) -> Void = { [weak effect] ready in
            if ready { effect?.selectedUntil = ProcessInfo.processInfo.systemUptime + 1 }
            completion(ready)
        }
        if effect.isReady && !effect.isCompiling { deliver(true); return }
        effect.readyCallbacks.append(deliver)
        request(effect)
    }

    @MainActor
    func trimUnusedPipelines() {
        var keep = ExitEngine.shared.overlay.activeEffectIDs
        if let editingID = ShaderEditingGuard.shared.editingID { keep.insert(editingID) }
        trimUnusedPipelines(demand: EffectDemand(settings: .shared), protected: keep)
    }

    func trimUnusedPipelines(demand: EffectDemand, protected: Set<String>,
                             now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard benchmarkCount == 0 else { return }
        var changed = false
        for effect in effects where effect.canEvict(demand: demand, protected: protected, now: now) {
            effect.pipeline = nil
            changed = true
        }
        if changed { objectWillChange.send() }
    }

    /// Omitting demand preserves complete CLI and installation health checks.
    func loadAll(synchronously: Bool = false, demand: EffectDemand? = nil) {
        let loadedPrelude = (try? String(contentsOf: Paths.builtInEffects.appendingPathComponent("prelude.metal"), encoding: .utf8)) ?? ""
        setPrelude(loadedPrelude)
        var list: [(effect: Effect, source: String)] = []
        var seen = Set<String>()
        for (files, origin) in preferredSources() {
            for url in files {
                let id = url.deletingPathExtension().lastPathComponent
                guard !seen.contains(id) else { continue }
                seen.insert(id)
                let src = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                let e = Effect(id: id, url: url, origin: origin,
                               meta: EffectMeta.parse(source: src, fallbackName: id),
                               modified: modificationDate(url))
                e.library = self
                if origin == .user { e.indexedHash = EffectGuard.hash(src) }
                list.append((e, src))
            }
        }
        effects = Self.sorted(list.map(\.effect))

        if synchronously {
            // Parallel multi-core Metal compilation for CLI tools (--check / --validate / --bench).
            var results = [CompileResult?](repeating: nil, count: list.count)
            let resultsLock = NSLock()
            DispatchQueue.concurrentPerform(iterations: list.count) { idx in
                let item = list[idx]
                let res = self.checked(source: item.source, id: item.effect.id,
                                       fileName: item.effect.url.lastPathComponent, prelude: loadedPrelude,
                                       origin: item.effect.origin, metadata: item.effect.meta)
                resultsLock.withLock { results[idx] = res }
            }
            for (idx, item) in list.enumerated() {
                if let res = results[idx] {
                    applyResult(res, meta: item.effect.meta, to: item.effect)
                }
            }
            objectWillChange.send()
            return
        }

        var requests = list
        if let demand {
            func priority(_ effect: Effect) -> EffectDemand.Priority {
                demand.priority(id: effect.id, events: effect.meta.events)
            }
            requests = list.filter { priority($0.effect) != .deferred }
                .sorted { priority($0.effect) < priority($1.effect) }
        }
        for item in requests {
            compile(item.effect, source: item.source, preludeSnapshot: loadedPrelude, metadata: item.effect.meta)
        }
    }

    /// Effect folders, highest priority first.
    private var folders: [(URL, EffectOrigin)] {
        [(userEffects, .user), (Paths.builtInEffects, .builtIn)]
    }

    private static func sorted(_ list: [Effect]) -> [Effect] {
        list.sorted { a, b in
            if a.isBuiltIn != b.isBuiltIn { return !a.isBuiltIn }   // user and market effects first
            return a.meta.displayName.localizedCompare(b.meta.displayName) == .orderedAscending
        }
    }

    /// Re-sorts after the interface language changes the display names.
    func sortByName() { effects = Self.sorted(effects) }

    private func metalFiles(in dir: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.pathExtension == "metal" && $0.lastPathComponent != "prelude.metal" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    // MARK: Compiling

    struct CompileResult {
        let pipeline: MTLRenderPipelineState?
        let error: String?
        /// The source was switched off by `EffectGuard` earlier.
        var guarded = false
        var sourceHash: String?
    }

    private func descriptor(for library: MTLLibrary) -> MTLRenderPipelineDescriptor? {
        guard let vertex = library.makeFunction(name: "exit_vertex"),
              let fragment = library.makeFunction(name: "exit_fragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return descriptor
    }

    /// Detached validation and previews always compile the supplied source. Only a checked
    /// built-in may use a bundle library, keyed by exactly the bytes compiled by the build script.
    func compile(source: String, fileName: String, prelude: String? = nil, origin: EffectOrigin? = nil) -> CompileResult {
        let pre = prelude ?? currentPrelude()
        let full = pre + "\n#line 1 \"\(fileName)\"\n" + source
        if origin == .builtIn, let url = ShaderCache.builtInURL(source: full),
           let library = try? device.makeLibrary(URL: url),
           let desc = descriptor(for: library),
           let ps = try? device.makeRenderPipelineState(descriptor: desc) {
            return CompileResult(pipeline: ps, error: nil)
        }
        do {
            let library = try device.makeLibrary(source: full, options: MTLCompileOptions())
            guard let desc = descriptor(for: library) else {
                return CompileResult(pipeline: nil, error: "Missing entry points (did the file define `effect`?)")
            }
            // Keep command-line checks with --effects-dir isolated from the app's disk cache.
            if origin == .user, userDirectory == nil, Paths.effectsDirOverride == nil {
                let url = shaderCache.archiveURL(source: full)
                if let ps = shaderCache.load(desc, from: url) {
                    return CompileResult(pipeline: ps, error: nil)
                }
                let ps = try device.makeRenderPipelineState(descriptor: desc)
                shaderCache.store(desc, at: url)
                return CompileResult(pipeline: ps, error: nil)
            }
            let ps = try device.makeRenderPipelineState(descriptor: desc)
            return CompileResult(pipeline: ps, error: nil)
        } catch {
            return CompileResult(pipeline: nil, error: Self.cleanCompilerLog(error.localizedDescription, fileName: fileName))
        }
    }

    /// Keeps only the diagnostics that point into the effect file.
    static func cleanCompilerLog(_ log: String, fileName: String) -> String {
        let lines = log.components(separatedBy: "\n")
        let relevant = lines.filter { $0.contains("error:") || $0.contains(fileName) }
        let text = (relevant.isEmpty ? lines : relevant).prefix(24).joined(separator: "\n")
        return text.replacingOccurrences(of: "Compilation failed: \n\n", with: "")
    }

    /// Compiles source that isn't in the library on the compile queue.
    func compileDetached(source: String, fileName: String, completion: @escaping (CompileResult) -> Void) {
        let pre = currentPrelude()
        compileQueue.addOperation { [weak self] in
            guard let self else { return }
            let result = self.checked(source: source, id: (fileName as NSString).deletingPathExtension, fileName: fileName, prelude: pre)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// A historical runtime guard must stay in force. Verify only the bundled
    /// source and entry points, without exposing a pipeline, creating a render
    /// command, changing an Effect or accessing the user's guard preferences.
    func verifyBundledForUpdate(_ resource: StartupHealth.BundledResource, completion: @escaping (Bool) -> Void) {
        compileQueue.addOperation { [self] in
            let success = autoreleasepool { () -> Bool in
                guard let source = try? String(contentsOf: resource.source, encoding: .utf8),
                      let prelude = try? String(contentsOf: resource.prelude, encoding: .utf8),
                      !source.isEmpty, !prelude.isEmpty else { return false }
                let name = resource.source.lastPathComponent
                let meta = EffectMeta.parse(source: source, fallbackName: name)
                if let need = meta.requires, !AppVersion.satisfies(need) { return false }
                return compile(source: source, fileName: name, prelude: prelude).pipeline != nil
            }
            DispatchQueue.main.async { completion(success) }
        }
    }

    /// Compiles unless the effect needs a newer Folio or was switched off for hanging the GPU.
    private func checked(source: String, id: String, fileName: String, prelude: String,
                         origin: EffectOrigin? = nil, metadata: EffectMeta? = nil) -> CompileResult {
        let hash = EffectGuard.hash(source)
        let meta = metadata ?? EffectMeta.parse(source: source, fallbackName: id)
        if let need = meta.requires, !AppVersion.satisfies(need) {
            return CompileResult(pipeline: nil, error: T("Needs Folio \(need) or later.", "需要 Folio \(need) 或更新版本。"), sourceHash: hash)
        }
        if let why = EffectGuard.reason(id: id, source: source) {
            return CompileResult(pipeline: nil, error: why, guarded: true, sourceHash: hash)
        }
        var result = compile(source: source, fileName: fileName, prelude: prelude, origin: origin)
        result.sourceHash = hash
        return result
    }

    /// Stops an effect that hung or crawled on the GPU. A hang or fault is remembered for that
    /// version of the file across launches; a crawl only for this session.
    func disable(_ effect: Effect, persist: Bool, reason: String) {
        guard effect.pipeline != nil else { return }
        log.error("disabled \(effect.id, privacy: .public): \(reason, privacy: .public)")
        if persist, let hash = effect.sourceHash { EffectGuard.remember(id: effect.id, hash: hash, reason: reason) }
        effect.pipeline = nil
        effect.error = reason
        effect.stoppedByGuard = true
        objectWillChange.send()
    }

    /// "Turn Back On" for an effect the guard stopped.
    func reenable(_ effect: Effect) {
        EffectGuard.forget(id: effect.id)
        effect.stoppedByGuard = false
        compile(effect)
    }

    private func applyResult(_ result: CompileResult, meta: EffectMeta, to effect: Effect) {
        effect.meta = meta
        effect.sourceHash = result.sourceHash
        effect.stoppedByGuard = result.guarded
        effect.monitor = EffectGuard.Monitor(effect: effect)
        effect.pipeline = result.pipeline
        effect.error = result.error
        if result.pipeline != nil { effect.revision += 1 }
        if let err = result.error { log.error("compile \(effect.id, privacy: .public): \(err, privacy: .public)") }
    }

    func compile(_ effect: Effect, source preloadedSource: String? = nil, preludeSnapshot: String? = nil,
                 metadata: EffectMeta? = nil, synchronously: Bool = false,
                 savedFile: ShaderFile? = nil, completion: ((Bool) -> Void)? = nil) {
        let url = effect.url
        let pre = preludeSnapshot ?? currentPrelude()
        effect.compileSequence &+= 1
        effect.isCompiling = true
        let seq = effect.compileSequence
        let work = { [weak self] in
            guard let self else { return }
            let src = preloadedSource ?? ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            let meta = metadata ?? EffectMeta.parse(source: src, fallbackName: effect.id)
            let result = self.checked(source: src, id: effect.id, fileName: url.lastPathComponent,
                                      prelude: pre, origin: effect.origin, metadata: meta)
            let apply = {
                guard effect.compileSequence == seq, self.effect(id: effect.id) === effect else {
                    if effect.compileSequence == seq { effect.finishCompilation(ready: false) }
                    completion?(false)
                    return
                }
                // The disk may have changed during compilation, before FSEvents
                // could supersede the request. Do not publish that stale pipeline.
                if let savedFile, (try? savedFile.check()) == nil {
                    self.rescan()
                    if effect.compileSequence == seq { effect.finishCompilation(ready: false) }
                    completion?(false)
                    return
                }
                self.applyResult(result, meta: meta, to: effect)
                effect.finishCompilation(ready: effect.isReady)
                self.objectWillChange.send()
                completion?(true)
            }
            if synchronously { apply() } else { DispatchQueue.main.async(execute: apply) }
        }
        if synchronously { work() } else { compileQueue.addOperation { work() } }
    }

    // MARK: Hot reload

    func startWatching() {
        guard stream == nil else { return }
        let paths = folders.map { $0.0.path } as CFArray
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let lib = Unmanaged<EffectLibrary>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { lib.rescan() }
        }
        stream = FSEventStreamCreate(nil, callback, &ctx, paths,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            FSEventStreamStart(stream)
        }
    }

    /// Picks up added, removed and edited files incrementally without recompiling unchanged shaders.
    func rescan() {
        let existingPrelude = currentPrelude()
        let newPrelude = (try? String(contentsOf: Paths.builtInEffects.appendingPathComponent("prelude.metal"), encoding: .utf8)) ?? existingPrelude
        if newPrelude != existingPrelude { loadAll(); return }

        var desired: [String: (url: URL, origin: EffectOrigin)] = [:]
        for (files, origin) in preferredSources().reversed() {   // lowest priority first, so higher ones win
            for url in files {
                desired[url.deletingPathExtension().lastPathComponent] = (url, origin)
            }
        }

        let known = Dictionary(uniqueKeysWithValues: effects.map { ($0.id, $0) })
        var nextList: [Effect] = []
        var toCompile: [Effect] = []
        var listChanged = Set(known.keys) != Set(desired.keys)

        for (id, spec) in desired {
            if let existing = known[id], existing.url == spec.url && existing.origin == spec.origin {
                let mod = modificationDate(spec.url)
                if spec.origin == .user {
                    let src = (try? String(contentsOf: spec.url, encoding: .utf8)) ?? ""
                    let hash = EffectGuard.hash(src)
                    if hash != existing.indexedHash {
                        existing.indexedHash = hash
                        toCompile.append(existing)
                    }
                } else if mod != existing.modified {
                    toCompile.append(existing)
                }
                existing.modified = mod
                nextList.append(existing)
            } else {
                listChanged = true
                let src = (try? String(contentsOf: spec.url, encoding: .utf8)) ?? ""
                let e = Effect(id: id, url: spec.url, origin: spec.origin,
                               meta: EffectMeta.parse(source: src, fallbackName: id),
                               modified: modificationDate(spec.url))
                e.library = self
                if spec.origin == .user { e.indexedHash = EffectGuard.hash(src) }
                nextList.append(e)
                toCompile.append(e)
            }
        }

        if listChanged {
            effects = Self.sorted(nextList)
        }
        for e in toCompile { compile(e) }
    }

    /// Starter template for creating a brand-new custom Metal effect.
    static func starterTemplate(name: String) -> String {
        """
        // @name \(name)
        // @name.zh \(name)
        // @description Gently scales down with a soft glow as it fades out.
        // @description.zh 轻轻缩小并伴随柔和光晕淡出。
        // @duration 0.55
        // @padding 80
        // @events close, quit, minimize

        float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
            float t = u.progress;
            if (t <= 0.0) return sampleWindow(tex, u, p);
            if (t >= 1.0) return float4(0.0);

            float e = easeInCubic(t);
            float scale = mix(1.0, 0.86, e);
            float2 c = windowCenter(u);
            float4 col = sampleWindow(tex, u, c + (p - c) / scale);

            // Subtle accent rim while dissolving
            float sd = windowSDF(u, c + (p - c) / scale);
            float rim = exp(-abs(sd) / (3.0 * u.scale)) * sin(PI * t) * 0.45;
            col.rgb += u.accent.rgb * rim;

            return col * (1.0 - e);
        }
        """
    }

    /// Copies an effect into the user folder so it can be edited; returns the new URL, or nil if copying fails.
    @discardableResult
    func duplicateToUserFolder(_ effect: Effect, newID: String? = nil) -> URL? {
        let id = newID ?? effect.id
        let dest = userEffects.appendingPathComponent("\(id).metal")
        if !FileManager.default.fileExists(atPath: dest.path) {
            do {
                try FileManager.default.copyItem(at: effect.url, to: dest)
            } catch {
                log.error("duplicate effect failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        if FileManager.default.fileExists(atPath: Paths.builtInEffects.appendingPathComponent(dest.lastPathComponent).path) {
            EffectOverride.set(.mine, id: id)
        }
        rescan()
        return dest
    }

    /// Record the new file timestamp before yielding to FSEvents. The editor can then preview
    /// the saved pipeline exactly once, unless another edit supersedes this compilation.
    func save(_ effect: Effect, source: String, replacing original: ShaderFile,
              completion: @escaping (Bool) -> Void) throws -> ShaderFile {
        guard effect.origin == .user, original.url.standardizedFileURL == effect.url.standardizedFileURL,
              self.effect(id: effect.id) === effect else { throw ShaderFile.Conflict.replaced }
        let saved = try original.replacing(with: source)
        // The original URL may still hold a prefetched timestamp from directory enumeration.
        var url = effect.url
        url.removeCachedResourceValue(forKey: .contentModificationDateKey)
        effect.modified = modificationDate(url)
        effect.indexedHash = EffectGuard.hash(source)
        compile(effect, source: source, savedFile: saved, completion: completion)
        return saved
    }

    /// Writes a new file, retaining the original ID when importing a deliberate override.
    func createUserEffect(id: String, source: String) throws -> URL {
        let dest = userEffects.appendingPathComponent("\(id).metal")
        try ShaderFile.create(source, at: dest)
        if FileManager.default.fileExists(atPath: Paths.builtInEffects.appendingPathComponent(dest.lastPathComponent).path) {
            EffectOverride.set(.mine, id: id)
        }
        rescan()
        return dest
    }

    @discardableResult
    func saveUserEffect(id: String, source: String) -> URL? {
        do {
            return try createUserEffect(id: id, source: source)
        } catch {
            log.error("save effect failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func uniqueUserID(base: String) -> String {
        let slug = base.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        let root = slug.isEmpty ? "effect" : String(slug.prefix(40))
        var id = root
        var n = 2
        while FileManager.default.fileExists(atPath: userEffects.appendingPathComponent("\(id).metal").path)
                || effects.contains(where: { $0.id == id }) {
            id = "\(root)-\(n)"; n += 1
        }
        return id
    }
}
