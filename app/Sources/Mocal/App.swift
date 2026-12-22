import SwiftUI
import AppKit

/// Mocal is one window: closing it quits the app (after asking), so the model
/// engine and agents never keep running unseen in the background.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// What a quit would interrupt; set by the Store.
    @MainActor static var quitImpact: () -> (working: Int, downloading: Bool) = { (0, false) }
    /// Set by AppUpdater right before relaunching into the updated bundle.
    @MainActor static var skipQuitConfirmation = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.skipQuitConfirmation { return .terminateNow }
        // Shutdown, restart and log-out must never be held up by a question.
        let reason = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        if let reason, [OSType(kAEShutDown), OSType(kAERestart), OSType(kAEReallyLogOut)].contains(reason) { return .terminateNow }
        let impact = Self.quitImpact()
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

/// Turns the window's close button and ⌘W into "ask, then quit".
struct CloseAsksToQuit: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { context.coordinator.attach(w) } }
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
            NSApp.terminate(nil)        // asks once; the window stays open if cancelled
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
        WindowGroup("Mocal") {
            ContentView().environmentObject(store).frame(minWidth: 640, minHeight: 440)
                .background(CloseAsksToQuit())
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { store.openFolder() }.keyboardShortcut("o")
            }
        }
        Settings { MocalSettings().environmentObject(store) }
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
    @Published private(set) var downloadNote: String?
    @Published var settings = AgentSettings.resolve()
    let engine = Engine()
    let updater = AppUpdater()
    private let tabsKey = "openFolders", recentsKey = "recentFolders"
    @Published private(set) var defaultModel: Manifest.Model?
    @Published private(set) var selectedModel: Manifest.Model?
    private var switchingModel = false
    private var downloadTask: Task<Void, Never>?

    init() {
        LegacyMigration.run()
        recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        for path in UserDefaults.standard.stringArray(forKey: tabsKey) ?? [] {
            if let url = Self.canonicalFolder(path) { add(url, save: false) }
        }
        selection = tabs.first?.id
        AppDelegate.quitImpact = { [weak self] in
            guard let self else { return (0, false) }
            var downloading = false
            switch self.setup { case .downloading, .verifying: downloading = true; default: break }
            return (self.tabs.filter(\.busy).count, downloading)
        }
        engine.onUnexpectedExit = { [weak self] in
            self?.setup = .unavailable("The model stopped. Try again to restart it and continue your conversation.")
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tabs.forEach { $0.close() }; self?.engine.stop() }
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

    func selectModel(_ model: Manifest.Model, download: Bool) async -> Bool {
        guard canSelectModel, !tabs.contains(where: \.busy) else { return false }
        if selectedModel?.directoryName != model.directoryName {
            switchingModel = true
            setup = .checking
            tabs.forEach { $0.reconnectForModelChange() }
            guard await engine.stopForModelChange() else {
                switchingModel = false
                setup = .unavailable("The previous model is still shutting down. Try again shortly.")
                return false
            }
            selectedModel = model
            await prepare()
            switchingModel = false
        }
        if download, case .needsConsent = setup { startDownload() }
        if download, case .downloadFailed = setup { startDownload() }
        return true
    }

    /// Launch with the pinned default, or recheck the explicitly selected model.
    func prepare() async {
        if defaultModel == nil { defaultModel = (try? Manifest.bundled())?.model }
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

    /// Called only from the consent button. Starts at once on any Mac: neither RAM
    /// nor current headroom is a reason not to download.
    func startDownload() {
        guard let m = selectedModel, downloadTask == nil else { return }
        let downloader = ModelDownloader()
        let base = m.totalBytes - ModelDownloader.remainingBytes(of: m, in: models)
        let received = Counter()
        downloader.onBytes = { n in
            let done = received.add(n)
            Task { @MainActor in
                self.setup = Setup.afterBytes(self.setup, received: base + done, total: m.totalBytes)
            }
        }
        setup = .downloading(received: base, total: m.totalBytes)
        downloadTask = Task {
            defer { downloadTask = nil; downloadNote = nil }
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
        guard let m = selectedModel else { await prepare(); return }
        if ModelDownloader.isInstalled(m, in: models) { await startEngine() } else { await prepare() }
    }

    private func startEngine() async {
        guard let m = selectedModel else { return }
        switch setup {
        case .starting, .ready: return
        default: break
        }
        let memory = Headroom.sample()
        switch Readiness.inference(model: m, availableBytes: memory.availableBytes,
                                   physicalBytes: ProcessInfo.processInfo.physicalMemory,
                                   pressure: memory.pressure) {
        case .criticalPressure:
            setup = .unavailable("Your Mac is under heavy memory pressure. Close some apps, then try again. The model is already downloaded.")
            return
        case .never(let need, let physical):
            setup = .unavailable("The model needs about \(need >> 30) GiB of memory in use and this Mac has \(physical >> 30) GiB. Its files are downloaded, but running it here is not supported.")
            return
        case .notNow(let need, let available):
            setup = .unavailable("Mocal needs about \(need >> 30) GiB of available memory. Your Mac can currently make about \(available >> 30) GiB available. Close some apps, then try again.")
            return
        case .ok: break
        }
        setup = .starting
        await engine.start(executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/oxil-server"),
                           modelDir: ModelDownloader.directory(of: m, in: models),
                           cacheDir: cacheDirectory)
        if engine.state == .ready {
            let contextWindow = await engine.contextWindow()
            guard engine.state == .ready else { return }
            settings.endpoint = engine.endpoint
            settings.contextWindow = contextWindow
            setup = .ready
        }
        else if case .failed(let why) = engine.state { setup = .unavailable("The model could not start (\(why)). Please try again.") }
        else if engine.state == .stopped { setup = .unavailable("The previous model is still shutting down. Try again shortly.") }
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
        guard let url = Self.canonicalFolder(path) else {
            recents.removeAll { $0 == path }; UserDefaults.standard.set(recents, forKey: recentsKey); return
        }
        add(url, save: true)
    }

    private func add(_ url: URL, save: Bool) {
        if let existing = tabs.first(where: { $0.folder == url }) { selection = existing.id; return }
        let tab = ProjectTab(folder: url, settings: { [unowned self] in
            var s = self.settings
            s.prefillBaselineTps = self.engine.prefillBaselineTps()
            return s
        })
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
