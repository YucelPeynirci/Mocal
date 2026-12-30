import SwiftUI
import AppKit
import Combine

/// Mocal is one window: closing it quits the app (after asking), so the model
/// engine and agents never keep running unseen in the background.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// What a quit would interrupt; set by the Store.
    @MainActor static var quitImpact: () -> (working: Int, downloading: Bool) = { (0, false) }
    /// Set by AppUpdater right before relaunching into the updated bundle.
    @MainActor static var skipQuitConfirmation = false
    /// Routes folders opened via Finder / `open -a Mocal.app <dir>` into tabs.
    @MainActor static var openFolders: (([URL]) -> Void)?
    @MainActor static var pendingFolders: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        let dirs = urls.filter {
            var isDir: ObjCBool = false
            return $0.isFileURL && FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue
        }
        guard !dirs.isEmpty else { return }
        MainActor.assumeIsolated {
            if let handler = Self.openFolders {
                handler(dirs)
            } else {
                Self.pendingFolders.append(contentsOf: dirs)
            }
            CloseAsksToQuit.mainWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.skipQuitConfirmation { return .terminateNow }
        // Shutdown, restart and log-out must never be held up by a question.
        let reason = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        if let reason, [OSType(kAEShutDown), OSType(kAERestart), OSType(kAEReallyLogOut)].contains(reason) { return .terminateNow }
        let impact = Self.quitImpact()
        guard impact.working > 0 || impact.downloading else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Mocal?"
        var lines = ["This closes Mocal and stops the AI model. Your chats are saved."]
        if impact.working > 0 {
            lines.insert("\(impact.working) task\(impact.working == 1 ? " is" : "s are") still running and will be stopped.", at: 0)
        }
        if impact.downloading { lines.insert("The model download will pause; it resumes next time.", at: 0) }
        alert.informativeText = lines.joined(separator: " ")
        alert.alertStyle = impact.working > 0 ? .warning : .informational
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}

/// Turns the main window's close button into "quit (asking only if work is active)"
/// and records the main window so ⌘W can distinguish it from Settings.
struct CloseAsksToQuit: NSViewRepresentable {
    @MainActor static weak var mainWindow: NSWindow?
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            if let w = v.window {
                Self.mainWindow = w
                context.coordinator.attach(w)
            }
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, NSWindowDelegate {
        private weak var original: NSWindowDelegate?
        func attach(_ w: NSWindow) {
            guard w.delegate !== self else { return }
            original = w.delegate
            w.delegate = self
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            NSApp.terminate(nil)        // asks if busy/downloading; stays open if cancelled
            return false
        }
        // Everything else still goes to SwiftUI's own window delegate.
        override func responds(to s: Selector!) -> Bool { super.responds(to: s) || original?.responds(to: s) == true }
        override func forwardingTarget(for s: Selector!) -> Any? { original?.responds(to: s) == true ? original : super.forwardingTarget(for: s) }
    }
}

@main
struct MocalApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()
    var body: some Scene {
        Window("Mocal", id: "main") {
            ContentView().environmentObject(store).tint(Color(red: 0.322, green: 0.549, blue: 0.922)).frame(minWidth: 640, minHeight: 440)
                .background(CloseAsksToQuit())
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { store.updater.checkManually() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { store.openFolder() }.keyboardShortcut("o")
                Button("Close Tab") {
                    if let key = NSApp.keyWindow, key !== CloseAsksToQuit.mainWindow {
                        key.performClose(nil)
                    } else if let tab = store.selectedTab {
                        store.requestClose(tab)
                    } else {
                        NSApp.terminate(nil)
                    }
                }.keyboardShortcut("w")
            }
            CommandGroup(after: .windowArrangement) {
                Button("Previous Tab") { store.selectAdjacentTab(offset: -1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                    .disabled(store.tabs.count < 2)
                Button("Next Tab") { store.selectAdjacentTab(offset: 1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                    .disabled(store.tabs.count < 2)
            }
        }
        Settings { MocalSettings().environmentObject(store).disabled(store.replacingApp) }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n: Int64 = 0
    func add(_ d: Int64) -> Int64 { lock.lock(); defer { lock.unlock() }; n += d; return n }
}

@MainActor
final class Store: ObservableObject {
    @Published var tabs: [ProjectTab] = []
    @Published var selection: UUID?
    @Published var setup: Setup = .checking
    @Published private(set) var recents: [String] = []
    @Published private(set) var recentNotice: String?
    @Published private(set) var downloadNote: String?
    @Published private(set) var downloadRateBytesPerSec: Double?
    @Published private(set) var engineNotice: String?
    @Published var ssdCacheLimitGiB: Int {
        didSet {
            let clamped = max(0, ssdCacheLimitGiB)
            if clamped != ssdCacheLimitGiB { ssdCacheLimitGiB = clamped; return }
            UserDefaults.standard.set(clamped, forKey: cacheLimitKey)
        }
    }
    @Published var settings = AgentSettings.resolve()
    let engine = Engine()
    let updater = AppUpdater()
    private let tabsKey = "openFolders", recentsKey = "recentFolders", cacheLimitKey = "ssdCacheLimitGiB"
    @Published private(set) var defaultModel: Manifest.Model?
    @Published private(set) var selectedModel: Manifest.Model?
    @Published private(set) var installedOptionalModels: [Manifest.Model] = []
    @Published private(set) var optionalDownload: OptionalDownload = .idle
    @Published private(set) var optionalDownloadRate: Double?
    @Published private(set) var switchingToModelName: String?
    private var switchingModel = false
    private var downloadTask: Task<Void, Never>?
    private var optionalDownloadTask: Task<Void, Never>?
    private var busyCancellables: [UUID: AnyCancellable] = [:]
    private var quitObserver: NSObjectProtocol?

    enum OptionalDownload: Equatable {
        case idle
        case downloading(model: Manifest.Model, received: Int64, total: Int64)
        case verifying(model: Manifest.Model, received: Int64, total: Int64)
        case failed(model: Manifest.Model, message: String)

        var isActive: Bool {
            switch self {
            case .downloading, .verifying: return true
            default: return false
            }
        }
    }

    var availableModels: [Manifest.Model] {
        var list: [Manifest.Model] = []
        if let def = defaultModel, ModelDownloader.isInstalled(def, in: models) {
            list.append(def)
        }
        list.append(contentsOf: installedOptionalModels)
        return list
    }

    func installedModel(forID id: String?) -> Manifest.Model? {
        guard let id else { return defaultModel }
        if let def = defaultModel, def.directoryName == id { return def }
        return installedOptionalModels.first(where: { $0.directoryName == id })
    }

    deinit {
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    }

    @Published var replacingApp = false
    var canUpdate: Bool {
        guard !replacingApp, !switchingModel, !optionalDownload.isActive,
              !tabs.contains(where: { $0.busy || $0.loadingConversation }) else { return false }
        switch setup {
        case .checking, .starting, .downloading, .verifying: return false
        default: return true
        }
    }

    var hasBusyTabs: Bool { tabs.contains(where: \.busy) }
    var selectedTab: ProjectTab? { tabs.first(where: { $0.id == selection }) }
    var tabDisplayNames: [URL: String] { TabLabels.displayNames(for: tabs.map(\.folder)) }

    init() {
        LegacyMigration.run()
        if UserDefaults.standard.object(forKey: cacheLimitKey) != nil {
            ssdCacheLimitGiB = max(0, UserDefaults.standard.integer(forKey: cacheLimitKey))
        } else {
            ssdCacheLimitGiB = Engine.defaultSsdCacheLimitGiB
        }
        recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        for path in UserDefaults.standard.stringArray(forKey: tabsKey) ?? [] {
            if let url = Self.canonicalFolder(path) { add(url, save: false) }
        }
        selection = tabs.first?.id
        AppDelegate.quitImpact = { [weak self] in
            guard let self else { return (0, false) }
            var downloading = self.optionalDownload.isActive
            switch self.setup { case .downloading, .verifying: downloading = true; default: break }
            return (self.tabs.filter(\.busy).count, downloading)
        }
        AppDelegate.openFolders = { [weak self] urls in
            for url in urls { self?.open(path: url.path) }
        }
        if !AppDelegate.pendingFolders.isEmpty {
            let queued = AppDelegate.pendingFolders
            AppDelegate.pendingFolders.removeAll()
            for url in queued { open(path: url.path) }
        }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tabs.forEach { $0.close() }; self?.engine.stop() }
        }
        engine.onUnexpectedExit = { [weak self] in
            guard let self else { return }
            if self.setup == .ready && !self.tabs.isEmpty {
                self.engineNotice = "The AI model stopped unexpectedly. Your open chats are preserved—restart the model to continue."
            } else {
                self.setup = .unavailable("The model stopped. Try again to restart it and continue your conversation.")
            }
        }
        // Terminal-style quits (kill, logout) skip willTerminate; stop children first.
        signal(SIGPIPE, SIG_IGN)
        for sig in [SIGTERM, SIGHUP, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.tabs.forEach { $0.close() }; self?.engine.stop() }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
        Task { await prepare() }
        updater.checkOnLaunch()
    }

    /// Inert store for in-process UI/visual tests (no network, engine, or UserDefaults side effects).
    init(inertForTesting: Bool) {
        self.ssdCacheLimitGiB = Engine.defaultSsdCacheLimitGiB
    }

    func seedVisualState(
        defaultModel: Manifest.Model?,
        selectedModel: Manifest.Model?,
        installedOptionalModels: [Manifest.Model] = [],
        optionalDownload: OptionalDownload = .idle,
        optionalDownloadRate: Double? = nil,
        switchingToModelName: String? = nil,
        recents: [String] = [],
        setup: Setup = .ready
    ) {
        self.defaultModel = defaultModel
        self.selectedModel = selectedModel
        self.installedOptionalModels = installedOptionalModels
        self.optionalDownload = optionalDownload
        self.optionalDownloadRate = optionalDownloadRate
        self.switchingToModelName = switchingToModelName
        self.recents = recents
        self.setup = setup
    }

    private var signalSources: [DispatchSourceSignal] = []

    enum Setup: Equatable {
        case checking, external
        case needsConsent(total: Int64, remaining: Int64, freeDisk: Int64)
        case downloading(received: Int64, total: Int64)
        case verifying(received: Int64, total: Int64)
        case downloadFailed(String)       // resumable: partial files are kept
        case starting
        case ready
        case unavailable(String)          // inference unsafe or engine failed: retry, never another model

        /// New bytes always resume the progress display, also after a file's checksum check.
        static func afterBytes(_ current: Setup, received: Int64, total: Int64) -> Setup {
            switch current {
            case .downloading, .verifying: return .downloading(received: received, total: total)
            default: return current
            }
        }
    }

    var models: URL { Self.support.appendingPathComponent("models", isDirectory: true) }
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mocal", isDirectory: true)
    }

    var modelDirectory: URL? {
        selectedModel.map { ModelDownloader.directory(of: $0, in: models) }
    }

    var cacheDirectory: URL {
        let cache = Self.support.appendingPathComponent("cache", isDirectory: true)
        guard let model = selectedModel, model.experimental == true else { return cache }
        return Self.support.appendingPathComponent("experimental-cache", isDirectory: true)
            .appendingPathComponent(model.directoryName, isDirectory: true)
    }

    var canSelectModel: Bool {
        guard defaultModel != nil, !switchingModel, downloadTask == nil else { return false }
        switch setup {
        case .starting, .checking, .external, .downloading, .verifying: return false
        default: return true
        }
    }

    private func readinessError(for model: Manifest.Model) -> String? {
        let memory = Headroom.sample()
        switch Readiness.inference(model: model, availableBytes: memory.availableBytes,
                                   physicalBytes: ProcessInfo.processInfo.physicalMemory,
                                   pressure: memory.pressure) {
        case .ok:
            return nil
        case .criticalPressure:
            return "Your Mac is under heavy memory pressure. Close some apps, then try again. The model is already downloaded."
        case .never(let need, let physical):
            return "The model needs about \(need >> 30) GiB of memory in use and this Mac has \(physical >> 30) GiB. Its files are downloaded, but running it here is not supported."
        case .notNow(let need, let available):
            return "Mocal needs about \(need >> 30) GiB of available memory. Your Mac can currently make about \(available >> 30) GiB available. Close some apps, then try again."
        }
    }

    func selectModel(_ model: Manifest.Model, download: Bool) async -> Bool {
        let outcome = await selectModelWithOutcome(model, download: download)
        if case .ready = outcome { return true }
        return false
    }

    func selectModelWithOutcome(_ model: Manifest.Model, download: Bool) async -> ModelSwitchOutcome {
        guard canSelectModel else {
            return .failed("Wait for the current model operation to finish, then try again.")
        }
        guard !tabs.contains(where: \.busy) else {
            return .failed("Finish running chats before switching models.")
        }
        if selectedModel?.directoryName != model.directoryName {
            let preserveWorkspace = (setup == .ready && !tabs.isEmpty && !download && ModelDownloader.isInstalled(model, in: models))
            if preserveWorkspace, let msg = readinessError(for: model) {
                return .failed(msg)
            }
            switchingModel = true
            switchingToModelName = model.name
            defer {
                switchingModel = false
                switchingToModelName = nil
            }
            if preserveWorkspace {
                tabs.forEach { $0.markNeedsAgentRefresh() }
            } else {
                setup = .checking
                tabs.forEach { $0.reconnectForModelChange() }
            }
            guard await engine.stopForModelChange() else {
                let msg = "The previous model is still shutting down. Try again shortly."
                if preserveWorkspace { engineNotice = msg } else { setup = .unavailable(msg) }
                return .failed(msg)
            }
            selectedModel = model
            if preserveWorkspace {
                await startEngine(preserveWorkspaceOverride: true)
                if engine.state == .ready { return .ready(switched: true) }
                return .failed(engineNotice ?? "Could not start \(model.name).")
            }
            await prepare()
        }
        if download, case .needsConsent = setup { startDownload() }
        if download, case .downloadFailed = setup { startDownload() }
        return .ready(switched: true)
    }

    /// Launch with the pinned default, or recheck the explicitly selected model.
    func prepare() async {
        if defaultModel == nil { defaultModel = (try? Manifest.bundled())?.model }
        refreshInstalledModels()
        if ProcessInfo.processInfo.environment["MOCAL_ENDPOINT"] != nil { setup = .external; return }
        if selectedModel == nil { selectedModel = defaultModel }
        guard let model = selectedModel else {
            setup = .unavailable("Mocal is incomplete. Please reinstall it.")
            return
        }
        if ModelDownloader.isInstalled(model, in: models) { await startEngine() }
        else {
            setup = .needsConsent(total: model.totalBytes,
                                  remaining: ModelDownloader.remainingBytes(of: model, in: models),
                                  freeDisk: ModelDownloader.free(at: models.existsOrParent))
        }
    }

    func refreshInstalledModels() {
        installedOptionalModels = ModelLibrary.load(in: models)
    }

    /// Ensures the single shared engine is running the requested model for a chat turn.
    /// Returns `.ready(switched: true)` when the engine switched models and the tab's agent should refresh.
    func ensureModelActive(_ modelID: String?, for tabID: UUID) async -> ModelSwitchOutcome {
        guard !replacingApp else { return .failed("An update is being installed.") }
        if setup == .external { return .ready(switched: false) }
        guard let target = installedModel(forID: modelID),
              ModelDownloader.isInstalled(target, in: models) else {
            return .failed("The selected model is no longer installed. Choose another model in the composer.")
        }
        if selectedModel?.directoryName == target.directoryName, engine.state == .ready {
            return .ready(switched: false)
        }
        if tabs.contains(where: { $0.id != tabID && $0.busy }) {
            let current = selectedModel?.name ?? "another model"
            return .failed("Another chat is currently using \(current). Wait for it to finish before switching to \(target.name).")
        }
        guard !switchingModel else {
            return .failed("A model switch is already in progress. Try again in a moment.")
        }
        if let msg = readinessError(for: target) {
            return .failed(msg)
        }
        switchingModel = true
        switchingToModelName = target.name
        defer {
            switchingModel = false
            switchingToModelName = nil
        }
        for tab in tabs where tab.id != tabID { tab.markNeedsAgentRefresh() }
        guard await engine.stopForModelChange() else {
            return .failed("The previous model is still shutting down. Try again shortly.")
        }
        selectedModel = target
        await startEngine(preserveWorkspaceOverride: true)
        if engine.state == .ready {
            return .ready(switched: true)
        }
        return .failed(engineNotice ?? "Could not start \(target.name). Try again or switch back to the default model.")
    }

    /// Downloads an optional Hugging Face model in the background without disrupting the active workspace.
    func downloadOptionalModel(_ model: Manifest.Model) {
        guard model.experimental == true, optionalDownloadTask == nil else { return }
        if ModelDownloader.isInstalled(model, in: models) {
            installedOptionalModels = ModelLibrary.add(model, in: models)
            optionalDownload = .idle
            return
        }
        let downloader = ModelDownloader()
        let base = model.totalBytes - ModelDownloader.remainingBytes(of: model, in: models)
        let received = Counter()
        let meter = TransferMeter()
        optionalDownloadRate = nil
        downloader.onBytes = { n in
            let done = received.add(n)
            let rate = meter.record(delta: n)
            guard meter.shouldShow(delta: n) || rate != nil else { return }
            Task { @MainActor in
                switch self.optionalDownload {
                case .downloading, .verifying:
                    self.optionalDownload = .downloading(model: model, received: base + done, total: model.totalBytes)
                default: break
                }
                if let rate { self.optionalDownloadRate = rate }
            }
        }
        optionalDownload = .downloading(model: model, received: base, total: model.totalBytes)
        optionalDownloadTask = Task {
            defer { optionalDownloadTask = nil; optionalDownloadRate = nil }
            let activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                                 reason: "Downloading optional AI model")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var attempt = 0
            while true {
                let before = received.add(0)
                do {
                    try await downloader.fetch(model, into: models, onVerify: {
                        Task { @MainActor in
                            if case .downloading = self.optionalDownload {
                                self.optionalDownload = .verifying(model: model, received: base + received.add(0), total: model.totalBytes)
                            }
                        }
                    })
                    installedOptionalModels = ModelLibrary.add(model, in: models)
                    optionalDownload = .idle
                } catch is CancellationError {
                    optionalDownload = .idle
                } catch let error as URLError where error.code == .cancelled {
                    optionalDownload = .idle
                } catch {
                    if received.add(0) > before { attempt = 0 }
                    attempt += 1
                    if DownloadRetry.isTransient(error), attempt <= DownloadRetry.maxAttempts {
                        if case .verifying = optionalDownload {
                            optionalDownload = .downloading(model: model, received: base + received.add(0), total: model.totalBytes)
                        }
                        if (try? await Task.sleep(for: DownloadRetry.delay(attempt: attempt))) != nil { continue }
                        optionalDownload = .idle
                    } else {
                        optionalDownload = .failed(model: model, message: DownloadRetry.message(for: error))
                    }
                }
                return
            }
        }
    }

    func cancelOptionalDownload() { optionalDownloadTask?.cancel() }

    func dismissOptionalDownload() {
        guard !optionalDownload.isActive else { return }
        optionalDownload = .idle
    }

    func removeOptionalModel(_ model: Manifest.Model) -> Bool {
        guard model.experimental == true,
              !hasBusyTabs,
              selectedModel?.directoryName != model.directoryName else { return false }
        guard let updated = try? ModelLibrary.remove(model, in: models, supportRoot: Self.support) else { return false }
        installedOptionalModels = updated
        for tab in tabs where tab.selectedModelID == model.directoryName {
            tab.selectedModelID = nil
        }
        return true
    }

    /// Called only from the consent button. Starts at once on any Mac: neither RAM
    /// nor current headroom is a reason not to download.
    func startDownload() {
        guard let m = selectedModel, downloadTask == nil else { return }
        let downloader = ModelDownloader()
        let base = m.totalBytes - ModelDownloader.remainingBytes(of: m, in: models)
        let received = Counter()
        let meter = TransferMeter()
        downloadRateBytesPerSec = nil
        downloader.onBytes = { n in
            let done = received.add(n)
            let rate = meter.record(delta: n)
            guard meter.shouldShow(delta: n) || rate != nil else { return }
            Task { @MainActor in
                self.setup = Setup.afterBytes(self.setup, received: base + done, total: m.totalBytes)
                if let rate { self.downloadRateBytesPerSec = rate }
            }
        }
        setup = .downloading(received: base, total: m.totalBytes)
        downloadTask = Task {
            defer { downloadTask = nil; downloadNote = nil; downloadRateBytesPerSec = nil }
            // A 28 GiB transfer must not be cut short by idle sleep.
            let activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                                 reason: "Downloading the AI model")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var attempt = 0
            while true {
                let before = received.add(0)
                do {
                    try await downloader.fetch(m, into: models, onVerify: { Task { @MainActor in
                        if case .downloading = self.setup { self.setup = .verifying(received: base + received.add(0), total: m.totalBytes) } } })
                    downloadNote = nil
                    if m.experimental == true {
                        installedOptionalModels = ModelLibrary.add(m, in: models)
                    }
                    await startEngine()
                } catch is CancellationError {
                    await prepare()
                } catch let error as URLError where error.code == .cancelled {
                    await prepare()
                } catch {
                    if received.add(0) > before { attempt = 0 }      // progress was made
                    attempt += 1
                    if DownloadRetry.isTransient(error), attempt <= DownloadRetry.maxAttempts {
                        downloadNote = "Connection interrupted. Resuming automatically…"
                        if case .verifying = setup { setup = .downloading(received: base + received.add(0), total: m.totalBytes) }
                        if (try? await Task.sleep(for: DownloadRetry.delay(attempt: attempt))) != nil { continue }
                        await prepare()
                    } else {
                        setup = .downloadFailed(DownloadRetry.message(for: error))
                    }
                }
                return
            }
        }
    }

    /// Keeps partial files; the next consent resumes them.
    func cancelDownload() { downloadTask?.cancel() }

    func retry() async {
        engineNotice = nil
        guard let m = selectedModel else { await prepare(); return }
        if ModelDownloader.isInstalled(m, in: models) { await startEngine() } else { await prepare() }
    }

    func restartEngine() async -> Bool {
        guard !hasBusyTabs else { return false }
        guard await engine.stopForModelChange() else { return false }
        engineNotice = nil
        await startEngine()
        return engine.state == .ready
    }

    func clearKVCache() async -> Bool {
        guard !hasBusyTabs else { return false }
        let wasRunning = engine.state == .ready || engine.state == .starting
        if wasRunning {
            guard await engine.stopForModelChange() else { return false }
        }
        do {
            try DiskUsage.clearKVCache(at: cacheDirectory)
        } catch {
            if wasRunning { await startEngine() }
            return false
        }
        if wasRunning {
            await startEngine()
        }
        return true
    }

    private func startEngine(preserveWorkspaceOverride: Bool = false) async {
        guard let m = selectedModel else { return }
        switch setup {
        case .starting: return
        case .ready where engine.state == .ready: return
        default: break
        }
        let preserveWorkspace = preserveWorkspaceOverride || (setup == .ready && !tabs.isEmpty)
        let memory = Headroom.sample()
        switch Readiness.inference(model: m, availableBytes: memory.availableBytes,
                                   physicalBytes: ProcessInfo.processInfo.physicalMemory,
                                   pressure: memory.pressure) {
        case .criticalPressure:
            let msg = "Your Mac is under heavy memory pressure. Close some apps, then try again. The model is already downloaded."
            if preserveWorkspace { engineNotice = msg } else { setup = .unavailable(msg) }
            return
        case .never(let need, let physical):
            let msg = "The model needs about \(need >> 30) GiB of memory in use and this Mac has \(physical >> 30) GiB. Its files are downloaded, but running it here is not supported."
            if preserveWorkspace { engineNotice = msg } else { setup = .unavailable(msg) }
            return
        case .notNow(let need, let available):
            let msg = "Mocal needs about \(need >> 30) GiB of available memory. Your Mac can currently make about \(available >> 30) GiB available. Close some apps, then try again."
            if preserveWorkspace { engineNotice = msg } else { setup = .unavailable(msg) }
            return
        case .ok: break
        }
        if !preserveWorkspace { setup = .starting }
        engineNotice = nil
        await engine.start(executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/micromlx"),
                           modelDir: ModelDownloader.directory(of: m, in: models),
                           cacheDir: cacheDirectory,
                           ssdMaxGiB: ssdCacheLimitGiB)
        if engine.state == .ready {
            let contextWindow = await engine.contextWindow()
            guard engine.state == .ready else { return }
            settings.endpoint = engine.endpoint
            settings.contextWindow = contextWindow
            setup = .ready
            engineNotice = nil
        }
        else if case .failed(let why) = engine.state {
            if preserveWorkspace { engineNotice = "The model could not restart (\(why)). Try again." }
            else { setup = .unavailable("The model could not start (\(why)). Please try again.") }
        }
        else if engine.state == .stopped {
            if preserveWorkspace { engineNotice = "The previous model is still shutting down. Try again shortly." }
            else { setup = .unavailable("The previous model is still shutting down. Try again shortly.") }
        }
    }

    // MARK: Folders. The canonical path is the whole identity; closing a tab deletes nothing.

    static func canonicalFolder(_ path: String) -> URL? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url { open(path: url.path) }
    }

    func open(path: String) {
        recentNotice = nil
        guard let url = Self.canonicalFolder(path) else {
            recents.removeAll { $0 == path }; UserDefaults.standard.set(recents, forKey: recentsKey)
            recentNotice = "Removed missing folder: \(URL(fileURLWithPath: path).lastPathComponent)"
            return
        }
        add(url, save: true)
    }

    func removeRecent(_ path: String) {
        recents.removeAll { $0 == path }
        UserDefaults.standard.set(recents, forKey: recentsKey)
    }

    func clearRecents() {
        recents = []
        recentNotice = nil
        UserDefaults.standard.set(recents, forKey: recentsKey)
    }

    func selectAdjacentTab(offset: Int) {
        guard tabs.count > 1, let selection,
              let idx = tabs.firstIndex(where: { $0.id == selection }) else { return }
        let next = (idx + offset + tabs.count) % tabs.count
        self.selection = tabs[next].id
    }

    func requestClose(_ tab: ProjectTab) {
        guard tab.busy else { close(tab); return }
        let alert = NSAlert()
        alert.messageText = "Stop task and close \(tab.name)?"
        alert.informativeText = "Mocal is still working in this folder. Closing the tab stops the current task. Your chat history is saved."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Stop and Close")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { close(tab) }
    }

    private func add(_ url: URL, save: Bool) {
        if let existing = tabs.first(where: { $0.folder == url }) { selection = existing.id; return }
        let tab = ProjectTab(folder: url, settings: { [weak self] in
            var s = self?.settings ?? AgentSettings.resolve()
            s.prefillBaselineTps = self?.engine.prefillBaselineTps()
            return s
        }, ensureModel: { [weak self] modelID, tabID in
            guard let self else { return .failed("Mocal is closing.") }
            return await self.ensureModelActive(modelID, for: tabID)
        })
        // Keep UpdateBanner's canInstall and other Store-driven UI live with tab.busy.
        busyCancellables[tab.id] = tab.$busy.combineLatest(tab.$loadingConversation).sink { [weak self] _ in self?.objectWillChange.send() }
        tabs.append(tab)
        selection = tab.id
        if save {
            recents = Array(([url.path] + recents.filter { $0 != url.path }).prefix(10))
            UserDefaults.standard.set(recents, forKey: recentsKey)
            persistTabs()
        }
    }

    func close(_ tab: ProjectTab) {
        tab.close()
        busyCancellables.removeValue(forKey: tab.id)
        tabs.removeAll { $0.id == tab.id }
        if selection == tab.id { selection = tabs.last?.id }
        persistTabs()
    }

    private func persistTabs() { UserDefaults.standard.set(tabs.map(\.folder.path), forKey: tabsKey) }
}

extension URL {
    /// The nearest ancestor that exists (free-space queries need a real path).
    var existsOrParent: URL {
        var u = self
        while !FileManager.default.fileExists(atPath: u.path), u.pathComponents.count > 1 { u.deleteLastPathComponent() }
        return u
    }
}

/// Disambiguates open folder tab titles when two tabs share the same leaf folder name.
enum TabLabels {
    static func displayNames(for folders: [URL]) -> [URL: String] {
        var counts: [String: Int] = [:]
        for url in folders { counts[url.lastPathComponent, default: 0] += 1 }
        var result: [URL: String] = [:]
        for url in folders {
            let leaf = url.lastPathComponent
            if (counts[leaf] ?? 0) > 1 {
                let parent = url.deletingLastPathComponent().lastPathComponent
                result[url] = parent.isEmpty || parent == "/" ? leaf : "\(parent)/\(leaf)"
            } else {
                result[url] = leaf
            }
        }
        return result
    }
}

/// Thread-safe smoothed download throughput tracker (bytes/sec).
final class TransferMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastSample = Date()
    private var windowBytes: Int64 = 0
    private var ewma: Double?
    private var lastShown: Date?

    /// Data arrives hundreds of times a second; the screen needs about ten updates.
    /// Corrections always pass. The caller's byte count is exact either way.
    func shouldShow(delta: Int64, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if delta > 0, let lastShown, (0..<0.1).contains(now.timeIntervalSince(lastShown)) { return false }
        lastShown = now
        return true
    }

    func record(delta: Int64, now: Date = Date()) -> Double? {
        lock.lock(); defer { lock.unlock() }
        if delta <= 0 {
            windowBytes = 0
            lastSample = now
            return nil
        }
        windowBytes += delta
        let elapsed = now.timeIntervalSince(lastSample)
        guard elapsed >= 0.5 else { return nil }
        let instant = Double(windowBytes) / elapsed
        ewma = ewma.map { $0 * 0.7 + instant * 0.3 } ?? instant
        windowBytes = 0
        lastSample = now
        return ewma
    }
}

enum DownloadProgress {
    static func etaText(remainingBytes: Int64, rateBytesPerSec: Double?) -> String? {
        guard remainingBytes > 0, let rate = rateBytesPerSec, rate >= 1024 else { return nil }
        let seconds = Int((Double(remainingBytes) / rate).rounded())
        if seconds < 5 { return "a few seconds left" }
        if seconds < 60 { return "~\(seconds)s left" }
        let minutes = (seconds + 30) / 60
        if minutes < 60 { return "~\(minutes) min left" }
        let hours = minutes / 60
        let remMin = minutes % 60
        return remMin == 0 ? "~\(hours)h left" : "~\(hours)h \(remMin)m left"
    }
}
