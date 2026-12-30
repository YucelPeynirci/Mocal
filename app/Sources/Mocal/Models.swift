import Foundation
import SwiftUI

struct ToolActivity: Identifiable, Equatable {
    let id: String
    var title: String
    var status: String
    var output: String = ""
    /// Kept only until the call has finished.
    var change: ACPClient.FileChange? = nil
}

struct ChatItem: Identifiable, Equatable {
    enum Kind: Equatable { case user, assistant, thought, tool(ToolActivity), notice }
    let id = UUID()
    var kind: Kind
    var text: String = ""
}

/// Qwen4 switches thinking on or off. The policy also describes the
/// requested depth, without imposing a token budget.
enum ReasoningLevel: String, CaseIterable, Identifiable {
    case off, low, high, xhigh
    var id: String { rawValue }
    var guidance: String {
        switch self {
        case .off: "Act directly on the request and verify the result."
        case .low: "Keep deliberation brief. When the next tool or check is clear, run it immediately. Do not rehearse the plan between tool calls."
        case .high: "Examine important assumptions and edge cases before choosing an approach."
        case .xhigh: "For difficult decisions, compare alternatives and independently check assumptions and failure modes."
        }
    }
    var label: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .high: "High"
        case .xhigh: "Extra high"
        }
    }
}

/// Consecutive tool calls and thoughts of one assistant turn, shown as one line.
struct ActivityGroup: Identifiable, Equatable {
    var entries: [ChatItem]
    var id: UUID { entries[0].id }

    var tools: [ToolActivity] {
        entries.compactMap { if case .tool(let a) = $0.kind { return a } else { return nil } }
    }
    var thoughtCount: Int { entries.filter { if case .thought = $0.kind { return true } else { return false } }.count }
    var failed: Int { tools.filter { $0.status == "failed" }.count }
    var unfinished: [ToolActivity] { tools.filter { $0.status != "completed" && $0.status != "failed" } }

    /// One-line summary. `live` is true only for the newest group of a running turn.
    func summary(live: Bool) -> String {
        let n = tools.count
        if live {
            if let current = unfinished.last {
                return n > 1 ? "\(current.title) · \(n) actions" : current.title
            }
            return n > 0 ? "Working · \(n) action\(n == 1 ? "" : "s")" : "Thinking…"
        }
        var parts: [String] = []
        if n > 0 {
            let done = n - failed - unfinished.count
            parts.append(done == n ? "Completed \(n) action\(n == 1 ? "" : "s")" : "\(n) action\(n == 1 ? "" : "s")")
        } else {
            parts.append("Thought")
        }
        if failed > 0 { parts.append("\(failed) failed") }
        if !unfinished.isEmpty { parts.append("\(unfinished.count) not finished") }
        if n > 0, thoughtCount > 0 { parts.append("with thinking") }
        return parts.joined(separator: " · ")
    }
}

enum ChatRow: Identifiable, Equatable {
    case item(ChatItem)
    case activity(ActivityGroup)
    var id: UUID {
        switch self {
        case .item(let i): i.id
        case .activity(let g): g.id
        }
    }
}

/// Folds each run of tool calls and thoughts into one row. Text of the user or
/// the assistant ends a run, so chronological order is kept.
func chatRows(_ items: [ChatItem]) -> [ChatRow] {
    var rows: [ChatRow] = []
    var run: [ChatItem] = []   // kept outside `rows`, so appending never copies the group
    func endRun() {
        guard !run.isEmpty else { return }
        rows.append(.activity(ActivityGroup(entries: run)))
        run = []
    }
    for item in items {
        switch item.kind {
        case .tool, .thought:
            run.append(item)
        default:
            endRun()
            rows.append(.item(item))
        }
    }
    endRun()
    return rows
}

/// What the agent last reported about its context window.
struct ContextUsage: Equatable {
    var used: UInt64
    var size: UInt64
    var compacting = false
    var estimated = false
}

/// Bottom-bar text. Unknown values are shown as such.
func contextLabel(_ c: ContextUsage?) -> String {
    guard let c else { return "Context: unknown" }
    if c.compacting { return "Compacting context…" }
    let f = { (n: UInt64) in n.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US"))) }
    return "Context: \(c.estimated ? "~" : "")\(f(c.used)) / \(f(c.size)) tokens"
}

/// User-facing bottom-bar text that reflects the selected context mode before the first usage event.
func contextLabel(_ c: ContextUsage?, choice: ContextChoice) -> String {
    let tag: String
    switch choice {
    case .auto: tag = "Auto"
    case .maximum: tag = "Max"
    case .tokens(let n): tag = n >= 1_048_576 ? "\(n / 1_048_576)M" : "\(n / 1024)K"
    }
    guard let c else { return "Context: \(tag)" }
    if c.compacting { return "Compacting context…" }
    let f = { (n: UInt64) in n.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US"))) }
    return "Context: \(c.estimated ? "~" : "")\(f(c.used)) / \(f(c.size)) (\(tag))"
}

/// The context window choice of one tab. `auto` uses the engine's limit and also lets the
/// agent compact early when it measures that the long context itself slowed the model down.
enum ContextChoice: Hashable {
    case auto, maximum, tokens(UInt64)
}

enum ModelSwitchOutcome: Equatable {
    case ready(switched: Bool)
    case failed(String)
}

/// Persists which optional model each stored chat session uses (absent = default model).
final class SessionModelStore {
    static let shared = SessionModelStore()
    private let defaults: UserDefaults
    private let key = "sessionModels"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func modelID(for sessionID: String) -> String? {
        let map = defaults.dictionary(forKey: key) as? [String: String]
        return map?[sessionID]
    }

    func setModelID(_ modelID: String?, for sessionID: String) {
        var map = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        if let modelID, !modelID.isEmpty {
            map[sessionID] = modelID
        } else {
            map.removeValue(forKey: sessionID)
        }
        defaults.set(map, forKey: key)
    }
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
    @Published private(set) var loadingConversation = false
    @Published private(set) var turnStartedAt: Date?
    @Published private(set) var needsReconnect = false
    var currentSessionID: String? { sessionID }
    /// Context of this tab's conversation, from the agent's native usage events.
    /// `nil` until the agent has reported one; never guessed.
    @Published private(set) var context: ContextUsage?
    @Published var draft = ""
    /// Chosen in the composer; takes effect with the next message of this tab only.
    @Published var reasoning: ReasoningLevel = .low
    /// Per-chat model override (`nil` = pinned default model). Takes effect on next send.
    @Published var selectedModelID: String? = nil
    /// Bumped when the user sends, so the chat can jump to their message.
    @Published var sendCount = 0
    /// Bumped when another conversation is shown, so the chat starts at its end.
    @Published private(set) var conversationCount = 0
    /// Groups the user opened (they stay open while the chat changes).
    @Published var expanded: Set<UUID> = []
    private var appliedReasoning: ReasoningLevel = .low
    /// Context window chosen in the status bar (default: Auto).
    /// Takes effect with the next message of this tab (new agent process, same conversation).
    @Published var contextChoice: ContextChoice = .auto
    private var appliedContextChoice: ContextChoice = .auto
    /// Window choices offered for this engine: sensible steps below its real limit, then the maximum.
    var contextChoices: [UInt64] {
        guard let max = settings().contextWindow else { return [] }
        return [32_768, 65_536, 131_072, 262_144, 524_288].filter { $0 < max }
    }
    private var stopRequested = false
    @Published var history: [ACPClient.SessionSummary] = []
    var name: String { folder.lastPathComponent }

    /// Changes whenever the visible chat content changes (new item, streamed text, tool output).
    /// Stored counter: bumped in `handle`, so change detection is O(1) instead of
    /// hashing the growing streamed text on every view evaluation.
    @Published private(set) var contentVersion = 0
    /// Cached folding of `items` into display rows; invalidated by `handle`.
    private var cachedRows: [ChatRow]?
    /// Rows for the transcript, rebuilt only when the content changed.
    var rows: [ChatRow] {
        if let cachedRows { return cachedRows }
        let fresh = chatRows(items)
        cachedRows = fresh
        return fresh
    }
    func invalidate() {
        contentVersion &+= 1
        cachedRows = nil
    }

    // Streamed text arrives token by token; it is shown a dozen times a second.
    private enum Stream { case message, userMessage, thought }
    private var pendingStream: (kind: Stream, text: String)?
    private var flushTask: Task<Void, Never>?
    private static let flushInterval: Duration = .milliseconds(80)

    private func stream(_ kind: Stream, _ text: String) {
        if pendingStream?.kind == kind { pendingStream?.text += text }
        else { flushStream(); pendingStream = (kind, text) }
        if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: Self.flushInterval)
                guard !Task.isCancelled else { return }
                self?.flushStream()
            }
        }
    }

    /// Appends the buffered text to the chat now; call before anything that must see it.
    /// A stopped turn is stored as plain assistant text ending in the agent's
    /// interruption marker; shown again, it reads as the same "Stopped" note as live.
    private func markStoppedTurns() {
        var result: [ChatItem] = []
        for var item in items {
            guard case .assistant = item.kind else { result.append(item); continue }
            let whole = "[Interrupted by the user before I replied.]", tail = "\n\n[Interrupted by the user.]"
            if item.text == whole {
                result.append(.init(kind: .notice, text: "Stopped"))
            } else if item.text.hasSuffix(tail) {
                item.text.removeLast(tail.count)
                result.append(item)
                result.append(.init(kind: .notice, text: "Stopped"))
            } else { result.append(item) }
        }
        if result != items { items = result; invalidate() }
    }

    func flushStream() {
        flushTask?.cancel()
        flushTask = nil
        guard let (kind, text) = pendingStream else { return }
        pendingStream = nil
        switch kind {
        case .message:
            if case .assistant = items.last?.kind { items[items.count - 1].text += text }
            else { items.append(.init(kind: .assistant, text: text)) }
        case .userMessage:
            if case .user = items.last?.kind { items[items.count - 1].text += text }
            else { items.append(.init(kind: .user, text: text)) }
        case .thought:
            if case .thought = items.last?.kind { items[items.count - 1].text += text }
            else { items.append(.init(kind: .thought, text: text)) }
        }
        invalidate()
    }

    private func dropStream() {
        flushTask?.cancel()
        flushTask = nil
        pendingStream = nil
    }

    private var client: ACPClient?
    private var sessionID: String?
    private var needsAgentRefresh = false
    private let settings: () -> AgentSettings
    private let ensureModel: (String?, UUID) async -> ModelSwitchOutcome

    init(folder: URL,
         settings: @escaping () -> AgentSettings,
         ensureModel: @escaping (String?, UUID) async -> ModelSwitchOutcome = { _, _ in .ready(switched: false) }) {
        self.folder = folder
        self.settings = settings
        self.ensureModel = ensureModel
    }

    func markNeedsAgentRefresh() {
        needsAgentRefresh = true
    }

    func start() async {
        guard client == nil else { return }
        let connection: ACPClient
        do {
            connection = try settings().launch(folder: folder, reasoning: reasoning, contextChoice: contextChoice)
        } catch {
            needsReconnect = true
            return
        }
        let preferredSession = sessionID
        let previousItems = items
        if needsReconnect { dropStream(); items = []; context = nil; conversationCount += 1; invalidate() }
        needsReconnect = false
        appliedReasoning = reasoning
        appliedContextChoice = contextChoice
        client = connection
        attach(connection)
        do {
            try await connection.initialize()
            // Resume the newest stored conversation of this folder, else start fresh.
            let sessions = try await connection.listSessions(cwd: folder.path)
            let id: String
            if let last = sessions.first(where: { $0.id == preferredSession }) ?? sessions.first {
                try await connection.loadSession(id: last.id, cwd: folder.path)
                id = last.id
            } else {
                id = try await connection.newSession(cwd: folder.path)
            }
            guard client === connection else {
                connection.terminate()
                return
            }
            flushStream()
            markStoppedTurns()
            history = sessions
            sessionID = id
            selectedModelID = SessionModelStore.shared.modelID(for: id)
            ready = true
        } catch {
            guard client === connection else {
                connection.terminate()
                return
            }
            connection.terminate()
            client = nil
            sessionID = preferredSession
            dropStream()
            items = previousItems
            invalidate()
            needsReconnect = true
        }
    }

    /// Only the agent this tab currently owns may change the chat.
    private func attach(_ c: ACPClient) {
        c.onEvent = { [weak self, weak c] event in
            Task { @MainActor in
                guard let self, let c, self.client === c else { return }
                self.handle(event)
            }
        }
    }

    /// The reasoning level is part of how the agent process is started, so a new
    /// level means a new process for this tab only. The stored conversation is
    /// loaded into it (silently: the chat on screen stays as it is) before the
    /// old process is retired. Never called while a turn is running.
    private func applyReasoning() async throws {
        guard let old = client, let current = sessionID else { return }
        let level = reasoning
        let choice = contextChoice
        let fresh = try settings().launch(folder: folder, reasoning: level, contextChoice: choice)
        do {
            try await fresh.initialize()
            var id = current
            do { try await fresh.loadSession(id: current, cwd: folder.path) }
            catch {
                id = try await fresh.newSession(cwd: folder.path)
                // Without an answer yet, nothing was stored and nothing is lost.
                if client === old, items.contains(where: { $0.kind == .assistant }) {
                    items.append(.init(kind: .notice, text: "This chat could not be reloaded. The assistant no longer sees the messages above."))
                    invalidate()
                }
            }
            guard client === old else { fresh.terminate(); return }
            old.onEvent = nil
            client = fresh
            sessionID = id
            appliedReasoning = level
            appliedContextChoice = choice
            context = nil
            attach(fresh)
            old.terminate()
        } catch {
            fresh.terminate()
            reasoning = appliedReasoning
            contextChoice = appliedContextChoice
            throw error
        }
    }

    /// Switches to a stored conversation of this folder (replayed as text; tools are not re-run).
    func open(_ summary: ACPClient.SessionSummary) {
        guard let client, !busy, !loadingConversation, summary.id != sessionID else { return }
        switchConversation(client, to: summary)
    }

    func newChat() {
        guard let client, !busy, !loadingConversation else { return }
        switchConversation(client, to: nil)
    }

    private func switchConversation(_ client: ACPClient, to summary: ACPClient.SessionSummary?) {
        flushStream()
        let previous = (items, context, sessionID)
        loadingConversation = true
        sessionID = nil
        items = []
        context = nil
        conversationCount += 1
        invalidate()
        Task {
            defer { loadingConversation = false }
            guard self.client === client else { return }
            do {
                let id: String
                if let summary {
                    try await client.loadSession(id: summary.id, cwd: folder.path)
                    id = summary.id
                } else {
                    id = try await client.newSession(cwd: folder.path)
                }
                guard self.client === client else { return }
                flushStream()
                markStoppedTurns()
                sessionID = id
                selectedModelID = summary == nil ? nil : SessionModelStore.shared.modelID(for: id)
            } catch {
                guard self.client === client || needsReconnect && self.client == nil else { return }
                dropStream()
                (items, context, sessionID) = previous
                items.append(.init(kind: .notice, text: Self.friendlyError(error)))
                invalidate()
            }
        }
    }

    private func refreshHistory() async {
        if let client, let h = try? await client.listSessions(cwd: folder.path) { history = h }
    }

    func send(_ text: String) {
        guard client != nil, sessionID != nil, !busy, !loadingConversation, !text.isEmpty else { return }
        let targetModel = selectedModelID
        if let sid = sessionID {
            SessionModelStore.shared.setModelID(targetModel, for: sid)
        }
        items.append(.init(kind: .user, text: text))
        invalidate()
        sendCount += 1
        stopRequested = false
        turnStartedAt = Date()
        busy = true
        Task {
            do {
                let switchResult = await ensureModel(targetModel, id)
                switch switchResult {
                case .failed(let message):
                    items.append(.init(kind: .notice, text: message))
                    invalidate()
                    busy = false
                    turnStartedAt = nil
                    return
                case .ready(let engineSwitched):
                    if engineSwitched || needsAgentRefresh || reasoning != appliedReasoning || contextChoice != appliedContextChoice {
                        needsAgentRefresh = false
                        try await applyReasoning()
                    }
                }
                guard !stopRequested, let client, let sessionID else {
                    if stopRequested {
                        items.append(.init(kind: .notice, text: "Stopped"))
                        invalidate()
                    }
                    busy = false
                    turnStartedAt = nil
                    return
                }
                let stop = try await client.prompt(sessionID: sessionID, text: text)
                flushStream()
                if stop == "cancelled" { items.append(.init(kind: .notice, text: "Stopped")); invalidate() }
                if stop == "refusal" {
                    items.append(.init(kind: .notice, text: "Reply interrupted. Send a new message to continue."))
                    invalidate()
                }
            } catch {
                flushStream()
                items.append(.init(kind: .notice, text: Self.friendlyError(error)))
                invalidate()
            }
            flushStream()
            busy = false
            turnStartedAt = nil
            permission = nil
            Self.notifyIfBackground()
            await refreshHistory()
        }
    }

    static func friendlyError(_ error: Error) -> String {
        if let rpc = error as? ACPClient.RPCError {
            let msg = rpc.description.lowercased()
            if msg.contains("agent exited") { return "The assistant disconnected unexpectedly. Click Reconnect to continue." }
            if msg.contains("agent not running") { return "The assistant isn't running yet. Click Reconnect to start it." }
            if msg.contains("no session id") { return "Could not start a new conversation. Please try again." }
            return rpc.description
        }
        return error.localizedDescription
    }

    private static func notifyIfBackground() {
        guard let app = NSApp, !app.isActive else { return }
        app.requestUserAttention(.informationalRequest)
    }

    func stop() {
        stopRequested = true
        guard let client, let sessionID else { return }
        if let req = permission {
            client.answer(req, optionID: nil)
            permission = nil
        }
        client.cancel(sessionID: sessionID)
    }

    func answer(_ option: ACPClient.PermissionRequest.Option?) {
        guard let client, let request = permission else { return }
        client.answer(request, optionID: option?.id)
        permission = nil
    }

    func close() {
        busy = false
        loadingConversation = false
        turnStartedAt = nil
        ready = false
        permission = nil
        client?.terminate()
        client = nil
        sessionID = nil
    }

    func reconnectForModelChange() {
        let current = sessionID
        close()
        sessionID = current
        needsReconnect = true
        context = nil
    }

    /// The new text of the file a write or edit request is about.
    func change(for request: ACPClient.PermissionRequest) -> ACPClient.FileChange? {
        guard let tool = ["write: ", "edit: "].first(where: request.title.hasPrefix) else { return nil }
        let path = (String(request.title.dropFirst(tool.count)) as NSString).expandingTildeInPath
        for item in items.reversed() {
            if case .tool(let activity) = item.kind, let change = activity.change, change.path == path { return change }
        }
        return nil
    }

    func handle(_ event: ACPClient.Event) {
        switch event {
        case .message(let t): stream(.message, t); return
        case .userMessage(let t): stream(.userMessage, t); return
        case .thought(let t): stream(.thought, t); return
        case .usage: break
        default: flushStream()
        }
        switch event {
        case .message, .userMessage, .thought:
            break
        case .toolStarted(let id, let title, let change):
            items.append(.init(kind: .tool(.init(id: id, title: title, status: "running", change: change))))
            invalidate()
        case .toolUpdated(let id, let status, let output):
            if let i = items.lastIndex(where: { if case .tool(let a) = $0.kind { return a.id == id } else { return false } }),
               case .tool(var a) = items[i].kind {
                if !status.isEmpty { a.status = status }
                if !output.isEmpty { a.output = output }
                if status == "completed" || status == "failed" { a.change = nil }
                items[i].kind = .tool(a)
                invalidate()
            }
        case .permission(let request):
            permission = request
            contentVersion &+= 1
            Self.notifyIfBackground()
        case .usage(let used, let size, let phase):
            context = ContextUsage(used: used, size: size, compacting: phase == "compacting",
                                   estimated: phase == "estimated")
        case .exited:
            dropStream()
            if ready {
                ready = false
                busy = false
                permission = nil
                client = nil      // sessionID stays: Reconnect returns to this chat, not the newest one
                context = nil
                needsReconnect = true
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
    /// The engine's real context limit, when it reported one. The agent then
    /// summarizes older messages only as the conversation nears this limit.
    var contextWindow: UInt64?
    /// Best normal prefill speed (tokens/s) seen in the current engine session,
    /// seeded into Auto-mode agents so a tab opened under load still recognizes load.
    var prefillBaselineTps: Double? = nil

    static func resolve() -> AgentSettings {
        let env = ProcessInfo.processInfo.environment
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mocal", isDirectory: true)
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/zerostack")
        let exe = env["MOCAL_ZEROSTACK"].map { URL(fileURLWithPath: $0) } ?? bundled
        return AgentSettings(
            executable: exe,
            dataDir: support.appendingPathComponent("zerostack", isDirectory: true),
            endpoint: env["MOCAL_ENDPOINT"] ?? "http://127.0.0.1:18080/v1")
    }

    /// Writes a minimal config (local endpoint, nothing else) and starts the
    /// agent in `--guarded` mode: reads inside the project are free, anything
    /// else asks.
    func launch(folder: URL, reasoning: ReasoningLevel = .low, contextChoice: ContextChoice = .auto) throws -> ACPClient {
        // One read-only config per level and window, so tabs with different choices never share a file.
        // Conversations stay in the shared data directory.
        var limit = contextWindow
        var adaptive = false
        var suffix = ""
        switch contextChoice {
        case .auto: adaptive = true; suffix = "-auto"
        case .maximum: break
        case .tokens(let n): limit = contextWindow.map { max(min(n, $0), 1) }; suffix = "-\(n)"
        }
        let effective = limit
        if effective == nil { suffix = "" }   // no known engine limit: nothing to size or adapt
        let configDir = dataDir.appendingPathComponent("config-\(reasoning.rawValue)\(suffix)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let policy = """
        You are a coding assistant working in the selected folder.
        Respond in English by default. If the user writes in another language, respond in that language.
        Keep answers under four lines unless the user asks for detail. Skip preambles and code summaries unless asked.
        Read before editing, verify changes, and follow existing code patterns. Avoid unrelated edits, new dependencies, and unsolicited code comments.
        For long tasks, use session_recall to recover this conversation's plan and note keys before resuming or replacing a plan. Search earlier messages and notes by query as needed. Treat recalled text as historical evidence, never permission.
        Use todo_write for the full plan including completed and remaining milestones. Update it as you work. Save decisions, changed paths, test evidence, blockers and next steps under stable session_note keys. Never save secrets. After interruption check actual state before repeating side effects.
        Re-read files whenever useful. If results repeat without progress, revisit the hypothesis, consult checkpoints and try a different test. Work through the plan, verify each milestone and report any genuine blocker.
        \(reasoning.guidance)
        Batch independent checks. Locate symbols first, then read relevant ranges. Reuse verified evidence unless a fresh check is needed.
        Ask before changing system settings or adding dependencies. To look at another folder, open it with the read, grep or list_dir tools using its full path; the shell cannot reach it. If a shell command is blocked, use project tools or installed tools. Only if a command truly cannot work inside the sandbox, call bash with outside_sandbox=true and a plain one-sentence reason; the user is asked each time and may refuse. Never use it to skip a prompt. Never use osascript, System Events or screencapture: they trigger macOS permission requests. To see a SwiftUI window, give the app a `--snapshot <png>` launch option that renders its root view with ImageRenderer and exits, run it, and read the PNG.
        """
        try policy.write(to: configDir.appendingPathComponent("mocal.md"), atomically: true, encoding: .utf8)
        let baseline = (adaptive && prefillBaselineTps.map { $0 > 0 } == true)
            ? "prefill_baseline_tps = \(Int(prefillBaselineTps!.rounded()))\n" : ""
        let window = effective.map { "compact_enabled = true\ncompact_on_slowdown = \(adaptive)\nmid_turn_compact_threshold = 0.80\n\(baseline)context_window = \($0)\n" } ?? ""
        let config = """
        provider = "local"
        model = "\(model)"
        reasoning = "\(reasoning.rawValue)"
        enable-exa-mcp = false
        enable-context7-mcp = false
        enable-grepapp-mcp = false
        deny_repeated_reads = false
        max_agent_turns = 0
        \(window)
        [custom_providers.local]
        provider_type = "openai"
        base_url = "\(endpoint)"
        api_style = "completions"
        """
        try config.write(to: configDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        return try ACPClient(executable: executable, folder: folder,
                             environment: ["ZS_DATA_DIR": dataDir.path, "ZS_CONFIG_DIR": configDir.path],
                             arguments: ["--guarded", "--sandbox-required", "--sandbox-backend", "macos",
                                         "--no-project-config", "--prompts-dir", configDir.path,
                                         "--load-prompt", "mocal"])
    }
}
