import Foundation
import SwiftUI

struct ToolActivity: Identifiable {
    let id: String
    var title: String
    var status: String
    var output: String = ""
}

struct ChatItem: Identifiable {
    enum Kind { case user, assistant, thought, tool(ToolActivity), notice }
    let id = UUID()
    var kind: Kind
    var text: String = ""
}

/// One project tab: one agent process, one ACP session.
@MainActor
final class ProjectTab: ObservableObject, Identifiable {
    let id = UUID()
    let folder: URL
    @Published var items: [ChatItem] = []
    @Published var busy = false {
        didSet {
            guard busy != oldValue else { return }
            // Long agent tasks must survive the Mac's idle sleep; the display may still sleep.
            if busy {
                activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                                 reason: "Agent task in \(name)")
            } else if let a = activity {
                ProcessInfo.processInfo.endActivity(a); activity = nil
            }
        }
    }
    private var activity: NSObjectProtocol?
    @Published var permission: ACPClient.PermissionRequest?
    @Published var ready = false
    @Published var history: [ACPClient.SessionSummary] = []
    var name: String { folder.lastPathComponent }

    private var client: ACPClient?
    private var sessionID: String?
    private let settings: () -> AgentSettings

    init(folder: URL, settings: @escaping () -> AgentSettings) {
        self.folder = folder
        self.settings = settings
    }

    func start() async {
        guard client == nil else { return }
        do {
            let client = try settings().launch(folder: folder)
            self.client = client
            client.onEvent = { [weak self] event in Task { @MainActor in self?.handle(event) } }
            try await client.initialize()
            // Resume the newest stored conversation of this folder, else start fresh.
            history = try await client.listSessions(cwd: folder.path)
            if let last = history.first {
                try await client.loadSession(id: last.id, cwd: folder.path)
                sessionID = last.id
            } else {
                sessionID = try await client.newSession(cwd: folder.path)
            }
            ready = true
        } catch {
            items.append(.init(kind: .notice, text: "Agent unavailable: \(error)"))
        }
    }

    /// Switches to a stored conversation of this folder (replayed as text; tools are not re-run).
    func open(_ summary: ACPClient.SessionSummary) {
        guard let client, !busy, summary.id != sessionID else { return }
        Task {
            do {
                items = []
                try await client.loadSession(id: summary.id, cwd: folder.path)
                sessionID = summary.id
            } catch { items.append(.init(kind: .notice, text: "\(error)")) }
        }
    }

    func newChat() {
        guard let client, !busy else { return }
        Task {
            do {
                items = []
                sessionID = try await client.newSession(cwd: folder.path)
            } catch { items.append(.init(kind: .notice, text: "\(error)")) }
        }
    }

    private func refreshHistory() async {
        if let client, let h = try? await client.listSessions(cwd: folder.path) { history = h }
    }

    func send(_ text: String) {
        guard let client, let sessionID, !busy, !text.isEmpty else { return }
        items.append(.init(kind: .user, text: text))
        busy = true
        Task {
            do {
                let stop = try await client.prompt(sessionID: sessionID, text: text)
                if stop == "cancelled" { items.append(.init(kind: .notice, text: "Stopped")) }
                if stop == "refusal" {
                    items.append(.init(kind: .notice, text: "Reply interrupted. Send a new message to continue."))
                }
            } catch {
                items.append(.init(kind: .notice, text: "\(error)"))
            }
            busy = false
            permission = nil
            await refreshHistory()
        }
    }

    func stop() {
        guard let client, let sessionID else { return }
        client.cancel(sessionID: sessionID)
    }

    func answer(_ option: ACPClient.PermissionRequest.Option?) {
        guard let client, let request = permission else { return }
        client.answer(request, optionID: option?.id)
        permission = nil
    }

    func close() {
        busy = false
        client?.terminate()
        client = nil
    }

    private func handle(_ event: ACPClient.Event) {
        switch event {
        case .message(let t):
            if case .assistant = items.last?.kind { items[items.count - 1].text += t }
            else { items.append(.init(kind: .assistant, text: t)) }
        case .thought(let t):
            if case .thought = items.last?.kind { items[items.count - 1].text += t }
            else { items.append(.init(kind: .thought, text: t)) }
        case .toolStarted(let id, let title):
            items.append(.init(kind: .tool(.init(id: id, title: title, status: "running"))))
        case .toolUpdated(let id, let status, let output):
            if let i = items.lastIndex(where: { if case .tool(let a) = $0.kind { return a.id == id } else { return false } }),
               case .tool(var a) = items[i].kind {
                if !status.isEmpty { a.status = status }
                if !output.isEmpty { a.output = output }
                items[i].kind = .tool(a)
            }
        case .permission(let request):
            permission = request
        case .exited:
            if ready {
                ready = false
                busy = false
                items.append(.init(kind: .notice, text: "Agent stopped. Reopen the tab to resume the saved session."))
            }
        }
    }
}

/// How agents are launched: binary, isolated data directory, local endpoint.
struct AgentSettings {
    var executable: URL
    var dataDir: URL
    var endpoint: String
    var model: String = "qwen4"

    static func resolve() -> AgentSettings {
        let env = ProcessInfo.processInfo.environment
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SimpleMacAI", isDirectory: true)
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/zerostack")
        let exe = env["SIMPLEMACAI_ZEROSTACK"].map { URL(fileURLWithPath: $0) } ?? bundled
        return AgentSettings(
            executable: exe,
            dataDir: support.appendingPathComponent("zerostack", isDirectory: true),
            endpoint: env["SIMPLEMACAI_ENDPOINT"] ?? "http://127.0.0.1:18080/v1")
    }

    /// Writes a minimal config (local endpoint, nothing else) and starts the
    /// agent in `--guarded` mode: reads inside the project are free, anything
    /// else asks.
    func launch(folder: URL) throws -> ACPClient {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let config = """
        provider = "local"
        model = "\(model)"
        enable-exa-mcp = false
        [custom_providers.local]
        provider_type = "openai"
        base_url = "\(endpoint)"
        api_style = "completions"
        """
        try config.write(to: dataDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        return try ACPClient(executable: executable, folder: folder,
                             environment: ["ZS_DATA_DIR": dataDir.path, "ZS_CONFIG_DIR": dataDir.path],
                             arguments: ["--guarded", "--sandbox-required", "--sandbox-backend", "macos"])
    }
}
