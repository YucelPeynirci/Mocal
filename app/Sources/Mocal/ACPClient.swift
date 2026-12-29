import Foundation

/// Minimal ACP (JSON-RPC, newline-delimited) client for one ZeroStack process.
/// One process serves one project folder: ZeroStack runs tools in its launch
/// directory, so isolation between projects is process-level.
final class ACPClient: @unchecked Sendable {
    static func tokenCount(_ value: Any?) -> UInt64? {
        guard let value, type(of: value) == Int.self, let n = value as? Int else { return nil }
        return UInt64(exactly: n)
    }

    enum Event {
        case message(String)
        /// Replay of a stored user message while a conversation is loaded.
        case userMessage(String)
        case thought(String)
        case toolStarted(id: String, title: String, change: FileChange? = nil)
        case toolUpdated(id: String, status: String, output: String)
        case permission(PermissionRequest)
        /// Native `usage_update`: tokens in context, window size, and whether the
        /// figure is `measured`, `estimated` or a `compacting` run is in progress.
        case usage(used: UInt64, size: UInt64, phase: String)
        case exited
    }

    /// What a write or edit call is about to put in a file, shown before the user allows it.
    struct FileChange: Equatable {
        let path: String
        let text: String

        init?(_ input: [String: Any]?) {
            guard let input, let path = input["path"] as? String else { return nil }
            let edits = (input["edits"] as? [[String: Any]])?.map { edit in
                "At \(edit["line"] as? String ?? "?"):\n\(edit["lines"] as? String ?? "(delete)")"
            }.joined(separator: "\n\n")
            guard let text = input["content"] as? String ?? input["block"] as? String ?? edits else { return nil }
            self.path = (path as NSString).expandingTildeInPath
            let limit = 20_000
            self.text = text.count > limit
                ? "\(text.prefix(limit))\n[\(text.count - limit) more characters not shown]" : text
        }
    }

    struct PermissionRequest {
        struct Option { let id: String; let name: String; let kind: String }
        let rpcID: Any
        let title: String
        let options: [Option]
    }

    struct RPCError: Error, CustomStringConvertible {
        let description: String
    }

    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let queue = DispatchQueue(label: "acp")
    private var buffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    var onEvent: (@Sendable (Event) -> Void)?

    init(executable: URL, folder: URL, environment: [String: String], arguments: [String]) throws {
        process.executableURL = executable
        process.arguments = ["--acp"] + arguments
        process.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ZS_") }
        env.merge(environment) { _, new in new }
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard let self else { return }
            self.queue.async { self.consume(data) }
        }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                let waiting = self.pending
                self.pending = [:]
                for (_, c) in waiting { c.resume(throwing: RPCError(description: "agent exited")) }
                self.onEvent?(.exited)
            }
        }
        try process.run()
    }

    var isRunning: Bool { process.isRunning }

    func terminate() {
        stdout.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    // MARK: Requests

    func initialize() async throws {
        _ = try await request("initialize", ["protocolVersion": 1, "clientCapabilities": [String: Any]()])
    }

    func newSession(cwd: String) async throws -> String {
        let r = try await request("session/new", ["cwd": cwd, "mcpServers": [Any]()])
        guard let id = r["sessionId"] as? String else { throw RPCError(description: "no session id") }
        return id
    }

    func loadSession(id: String, cwd: String) async throws {
        _ = try await request("session/load", ["sessionId": id, "cwd": cwd, "mcpServers": [Any]()])
    }

    struct SessionSummary: Identifiable, Equatable {
        let id: String
        let title: String
        let updatedAt: String   // ISO-8601; sorts lexicographically
    }

    /// Stored conversations of one folder, newest first.
    func listSessions(cwd: String) async throws -> [SessionSummary] {
        let r = try await request("session/list", ["cwd": cwd])
        let all = (r["sessions"] as? [[String: Any]])?.compactMap { s -> SessionSummary? in
            guard let id = s["sessionId"] as? String else { return nil }
            return SessionSummary(id: id, title: s["title"] as? String ?? "", updatedAt: s["updatedAt"] as? String ?? "")
        } ?? []
        return all.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Returns the stop reason (`end_turn`, `cancelled`, ...).
    func prompt(sessionID: String, text: String) async throws -> String {
        let r = try await request("session/prompt", [
            "sessionId": sessionID,
            "prompt": [["type": "text", "text": text]],
        ])
        return r["stopReason"] as? String ?? "unknown"
    }

    func cancel(sessionID: String) {
        queue.async {
            self.send(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID]])
        }
    }

    func answer(_ request: PermissionRequest, optionID: String?) {
        let outcome: [String: Any] = optionID.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
        queue.async {
            self.send(["jsonrpc": "2.0", "id": request.rpcID, "result": ["outcome": outcome]])
        }
    }

    // MARK: Transport

    private func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                guard self.process.isRunning else {
                    cont.resume(throwing: RPCError(description: "agent not running"))
                    return
                }
                let id = self.nextID
                self.nextID += 1
                self.pending[id] = cont
                self.send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            }
        }
    }

    private func send(_ object: [String: Any]) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard process.isRunning, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        try? stdin.fileHandleForWriting.write(contentsOf: data)
    }

    /// Index up to which `buffer` has already been scanned for a newline, so each
    /// chunk only inspects newly arrived bytes (O(new bytes) instead of O(buffer)).
    private var scanPos = 0

    /// Splits incoming bytes into newline-delimited lines without rescanning the
    /// whole buffer, and hands each line to a non-copying parser.
    private func consume(_ data: Data) {
        buffer.append(data)
        var lineStart = 0
        while scanPos < buffer.count {
            if buffer[scanPos] == 0x0A {
                if let obj = JSONParser.parse(Data(buffer[lineStart..<scanPos])) as? [String: Any] { handle(obj) }
                lineStart = scanPos + 1
            }
            scanPos += 1
        }
        if lineStart > 0 {
            if lineStart == buffer.count {
                buffer.removeAll(keepingCapacity: true)
                scanPos = 0
            } else {
                buffer = Data(buffer[lineStart...])
                scanPos -= lineStart
            }
        }
    }

    private func handle(_ obj: [String: Any]) {
        if let method = obj["method"] as? String {
            handleNotification(method, obj)
            return
        }
        guard let id = obj["id"] as? Int, let cont = pending.removeValue(forKey: id) else { return }
        if let err = obj["error"] as? [String: Any] {
            cont.resume(throwing: RPCError(description: err["message"] as? String ?? "error"))
        } else {
            cont.resume(returning: obj["result"] as? [String: Any] ?? [:])
        }
    }

    private func handleNotification(_ method: String, _ obj: [String: Any]) {
        let params = obj["params"] as? [String: Any] ?? [:]
        if method == "session/request_permission", let rpcID = obj["id"] {
            let call = params["toolCall"] as? [String: Any] ?? [:]
            let options = (params["options"] as? [[String: Any]] ?? []).map {
                PermissionRequest.Option(id: $0["optionId"] as? String ?? "", name: $0["name"] as? String ?? "", kind: $0["kind"] as? String ?? "")
            }
            onEvent?(.permission(.init(rpcID: rpcID, title: call["title"] as? String ?? "tool", options: options)))
            return
        }
        guard method == "session/update", let update = params["update"] as? [String: Any],
              let kind = update["sessionUpdate"] as? String else { return }
        switch kind {
        case "agent_message_chunk":
            if let t = (update["content"] as? [String: Any])?["text"] as? String { onEvent?(.message(t)) }
        case "user_message_chunk":
            if let t = (update["content"] as? [String: Any])?["text"] as? String { onEvent?(.userMessage(t)) }
        case "agent_thought_chunk":
            if let t = (update["content"] as? [String: Any])?["text"] as? String { onEvent?(.thought(t)) }
        case "tool_call":
            onEvent?(.toolStarted(id: update["toolCallId"] as? String ?? "", title: update["title"] as? String ?? "tool",
                                  change: FileChange(update["rawInput"] as? [String: Any])))
        case "tool_call_update":
            let text = (update["content"] as? [[String: Any]])?.compactMap {
                (($0["content"] as? [String: Any])?["text"]) as? String
            }.joined(separator: "\n") ?? ""
            onEvent?(.toolUpdated(id: update["toolCallId"] as? String ?? "", status: update["status"] as? String ?? "", output: text))
        case "usage_update":
            guard let used = Self.tokenCount(update["used"]),
                  let size = Self.tokenCount(update["size"]), size > 0 else { return }
            let phase = (update["_meta"] as? [String: Any])?["phase"] as? String ?? "measured"
            onEvent?(.usage(used: used, size: size, phase: phase))
        default: break
        }
    }
}
