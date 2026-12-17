import SwiftUI
import AppKit

@main
struct SimpleMacAIApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup("SimpleMacAI") {
            ContentView().environmentObject(store).frame(minWidth: 640, minHeight: 440)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Project…") { store.openFolder() }.keyboardShortcut("o")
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
    @Published var setup: Setup = .idle
    @Published var settings = AgentSettings.resolve()
    let engine = Engine()
    private let defaultsKey = "projects"

    init() {
        for path in UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [] {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { add(URL(fileURLWithPath: path), save: false) }
        }
        selection = tabs.first?.id
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tabs.forEach { $0.close() }; self?.engine.stop() }
        }
        Task { await prepareEngine() }
    }

    enum Setup: Equatable {
        case idle, external
        case downloading(model: String, fraction: Double)
        case waitingForMemory(String)
        case starting, ready
        case failed(String)
    }

    private var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SimpleMacAI", isDirectory: true)
    }

    /// First run: pick a checkpoint from the memory that is usable now, download
    /// and verify it, then start the single shared engine. A developer endpoint
    /// (SIMPLEMACAI_ENDPOINT) bypasses all of this.
    func prepareEngine() async {
        if ProcessInfo.processInfo.environment["SIMPLEMACAI_ENDPOINT"] != nil { setup = .external; return }
        do {
            let manifestURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/manifest.json")
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            let available = Headroom.sample().availableBytes
            guard let choice = manifest.choose(availableBytes: available) else { throw ModelSetupError.sizeMismatch("manifest") }
            let models = support.appendingPathComponent("models", isDirectory: true)
            let total = Double(choice.model.totalBytes + (choice.drafter?.totalBytes ?? 0))
            let downloader = ModelDownloader()
            let received = Counter()
            downloader.onBytes = { n in
                let done = received.add(n)
                Task { @MainActor in self.setup = .downloading(model: choice.model.id, fraction: min(1, Double(done) / total)) }
            }
            setup = .downloading(model: choice.model.id, fraction: 0)
            try await downloader.fetch(choice.model, into: models)
            if let d = choice.drafter { try await downloader.fetch(d, into: models) }
            guard choice.fits else {
                setup = .waitingForMemory("\(choice.model.id) needs about \(Int(choice.model.working_set_gib)) GiB of usable memory; \(available >> 30) GiB is available now. Close other apps and retry.")
                return
            }
            setup = .starting
            await engine.start(executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/oxil-server"),
                               modelDir: models.appendingPathComponent(choice.model.id),
                               drafterDir: choice.drafter.map { models.appendingPathComponent($0.id) },
                               cacheDir: support.appendingPathComponent("cache", isDirectory: true))
            if engine.state == .ready { settings.endpoint = engine.endpoint; setup = .ready }
            else if case .failed(let why) = engine.state { setup = .failed(why) }
        } catch {
            setup = .failed("\(error)")
        }
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Open Project"
        if panel.runModal() == .OK, let url = panel.url { add(url, save: true) }
    }

    func add(_ url: URL, save: Bool) {
        if let existing = tabs.first(where: { $0.folder == url }) { selection = existing.id; return }
        let tab = ProjectTab(folder: url, settings: { [unowned self] in self.settings })
        tabs.append(tab)
        selection = tab.id
        if save { persist() }
    }

    func close(_ tab: ProjectTab) {
        tab.close()
        tabs.removeAll { $0.id == tab.id }
        if selection == tab.id { selection = tabs.last?.id }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(tabs.map(\.folder.path), forKey: defaultsKey)
    }
}
