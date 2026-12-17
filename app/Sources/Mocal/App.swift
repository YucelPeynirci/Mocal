import SwiftUI
import AppKit

@main
struct MocalApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup("Mocal") {
            ContentView().environmentObject(store).frame(minWidth: 640, minHeight: 440)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { store.openFolder() }.keyboardShortcut("o")
            }
        }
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
    private let tabsKey = "openFolders", recentsKey = "recentFolders"
    private var manifest: Manifest?
    private var downloadTask: Task<Void, Never>?

    init() {
        LegacyMigration.run()
        recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        for path in UserDefaults.standard.stringArray(forKey: tabsKey) ?? [] {
            if let url = Self.canonicalFolder(path) { add(url, save: false) }
        }
        selection = tabs.first?.id
        engine.onUnexpectedExit = { [weak self] in
            self?.setup = .unavailable("The model stopped. Try again to restart it and continue your conversation.")
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tabs.forEach { $0.close() }; self?.engine.stop() }
        }
        // Terminal-style quits (kill, logout) skip willTerminate; stop children first.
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
    }
    private var signalSources: [DispatchSourceSignal] = []

    enum Setup: Equatable {
        case checking, external
        case needsConsent(total: Int64, remaining: Int64, freeDisk: Int64)
        case downloading(received: Int64, total: Int64)
        case verifying
        case downloadFailed(String)       // resumable: partial files are kept
        case starting
        case ready
        case unavailable(String)          // inference unsafe or engine failed: retry, never another model
    }

    private var models: URL { Self.support.appendingPathComponent("models", isDirectory: true) }
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mocal", isDirectory: true)
    }

    /// Launch path: nothing to do if the verified model is there, otherwise ask once.
    /// MOCAL_ENDPOINT (developer use) bypasses model and engine.
    func prepare() async {
        if ProcessInfo.processInfo.environment["MOCAL_ENDPOINT"] != nil { setup = .external; return }
        do {
            let m = try Manifest.bundled()
            manifest = m
            if ModelDownloader.isInstalled(m.model, in: models) { await startEngine() }
            else {
                let dir = ModelDownloader.directory(of: m.model, in: models)
                setup = .needsConsent(total: m.model.totalBytes,
                                      remaining: ModelDownloader.remainingBytes(of: m.model, in: models),
                                      freeDisk: ModelDownloader.free(at: dir.deletingLastPathComponent().existsOrParent))
            }
        } catch { setup = .unavailable("Mocal is incomplete. Please reinstall it.") }
    }

    /// Called only from the consent button. Starts at once on any Mac: neither RAM
    /// nor current headroom is a reason not to download.
    func startDownload() {
        guard let m = manifest?.model, downloadTask == nil else { return }
        let downloader = ModelDownloader()
        let base = m.totalBytes - ModelDownloader.remainingBytes(of: m, in: models)
        let received = Counter()
        downloader.onBytes = { n in
            let done = received.add(n)
            Task { @MainActor in
                if case .downloading = self.setup { self.setup = .downloading(received: base + done, total: m.totalBytes) }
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
                        if case .downloading = self.setup { self.setup = .verifying } } })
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
        guard let m = manifest?.model else { await prepare(); return }
        if ModelDownloader.isInstalled(m, in: models) { await startEngine() } else { await prepare() }
    }

    private func startEngine() async {
        guard let m = manifest?.model else { return }
        switch setup {
        case .starting, .ready: return
        default: break
        }
        // Inference safety is separate from download: the model stays fixed, we only explain.
        switch Readiness.inference(model: m, availableBytes: Headroom.sample().availableBytes,
                                   physicalBytes: ProcessInfo.processInfo.physicalMemory) {
        case .never(let need, let physical):
            setup = .unavailable("The model needs about \(need >> 30) GiB of memory in use and this Mac has \(physical >> 30) GiB. Its files are downloaded, but running it here is not supported.")
            return
        case .notNow(let need, let available):
            setup = .unavailable("There is not enough free memory right now (about \(need >> 30) GiB needed, \(available >> 30) GiB available). Close some apps and try again.")
            return
        case .ok: break
        }
        setup = .starting
        await engine.start(executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/oxil-server"),
                           modelDir: ModelDownloader.directory(of: m, in: models),
                           cacheDir: Self.support.appendingPathComponent("cache", isDirectory: true))
        if engine.state == .ready { settings.endpoint = engine.endpoint; setup = .ready }
        else if case .failed(let why) = engine.state { setup = .unavailable("The model could not start (\(why)). Please try again.") }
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
        let tab = ProjectTab(folder: url, settings: { [unowned self] in self.settings })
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

private extension URL {
    /// The nearest ancestor that exists (free-space queries need a real path).
    var existsOrParent: URL {
        var u = self
        while !FileManager.default.fileExists(atPath: u.path), u.pathComponents.count > 1 { u.deleteLastPathComponent() }
        return u
    }
}
