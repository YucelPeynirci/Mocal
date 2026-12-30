import XCTest
@testable import Mocal

final class HeadroomTests: XCTestCase {
    func testSampleReportsPlausibleValues() {
        let h = Headroom.sample()
        XCTAssertGreaterThan(h.availableBytes, 0)
        XCTAssertTrue([1, 2, 4].contains(h.pressure.rawValue))
    }
}

@MainActor
final class EngineTests: XCTestCase {
    func testImmediateExitAllowsRetry() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = Engine()
        for _ in 0..<2 {
            await engine.start(executable: URL(fileURLWithPath: "/usr/bin/false"),
                               modelDir: dir, cacheDir: dir)
            guard case .failed = engine.state else {
                return XCTFail("An immediate engine exit must finish startup with a failure")
            }
        }
    }

    func testStopForModelChangeForceKillsHungProcess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheDir = root.appendingPathComponent("cache")
        let modelDir = root.appendingPathComponent("model")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        // Create a script that ignores SIGTERM so the escalation path is exercised.
        let script = root.appendingPathComponent("stub-engine.sh")
        try "#!/bin/sh\ntrap '' TERM\nsleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let engine = Engine()
        // start() will poll /health and eventually fail, but the process is running.
        // Launch start in a background task, wait briefly, then call stopForModelChange.
        let startTask = Task {
            await engine.start(executable: script, modelDir: modelDir, cacheDir: cacheDir, ssdMaxGiB: 0)
        }
        // Give the process a moment to launch.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(engine.state, .starting)
        let result = await engine.stopForModelChange()
        XCTAssertTrue(result, "stopForModelChange must succeed after force-killing a SIGTERM-ignoring process")
        XCTAssertEqual(engine.state, .stopped)
        startTask.cancel()
    }

    func testStopForModelChangeOnStoppedEngineReturnsTrue() async throws {
        let engine = Engine()
        XCTAssertEqual(engine.state, .stopped)
        let result = await engine.stopForModelChange()
        XCTAssertTrue(result, "stopForModelChange on a stopped engine must return true")
        XCTAssertEqual(engine.state, .stopped)
    }
}

/// End-to-end against a real ZeroStack binary and tests/support/stub_openai.py
/// (port 18999). Skipped unless MOCAL_ZEROSTACK is set.
@MainActor
final class ProjectTabTests: XCTestCase {
    func testReconnectAfterHandshakeFailurePreservesDraft() async throws {
        guard let exe = ProcessInfo.processInfo.environment["MOCAL_ZEROSTACK"] else {
            throw XCTSkip("MOCAL_ZEROSTACK not set")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = AgentSettings(executable: URL(fileURLWithPath: "/usr/bin/false"),
                                     dataDir: root.appendingPathComponent("data"), endpoint: "http://127.0.0.1:18999/v1")
        let tab = ProjectTab(folder: folder, settings: { settings })
        defer { tab.close() }
        tab.draft = "Keep this unsent message"
        await tab.start()
        XCTAssertFalse(tab.ready)
        XCTAssertTrue(tab.needsReconnect)
        settings.executable = URL(fileURLWithPath: exe)
        await tab.start()
        XCTAssertTrue(tab.ready)
        XCTAssertFalse(tab.needsReconnect)
        XCTAssertEqual(tab.draft, "Keep this unsent message")
    }

    func testReconnectReturnsToTheOpenChatNotTheNewest() async throws {
        guard let exe = ProcessInfo.processInfo.environment["MOCAL_ZEROSTACK"] else {
            throw XCTSkip("MOCAL_ZEROSTACK not set")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("two-chats")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = AgentSettings(executable: URL(fileURLWithPath: exe), dataDir: root.appendingPathComponent("data"),
                                     endpoint: "http://127.0.0.1:18999/v1", model: "stub")
        let tab = ProjectTab(folder: folder, settings: { settings })
        defer { tab.close() }
        func idle() async throws {
            for _ in 0..<100 where tab.busy || tab.loadingConversation { try await Task.sleep(for: .milliseconds(100)) }
        }
        await tab.start()
        tab.send("lang?")
        try await idle()
        let older = try XCTUnwrap(tab.currentSessionID)
        tab.newChat()
        try await idle()
        try await Task.sleep(for: .milliseconds(1100))   // stored times have one-second steps
        tab.send("lang?")
        try await idle()
        for _ in 0..<50 where tab.history.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNotEqual(tab.history.first?.id, older)
        tab.open(try XCTUnwrap(tab.history.first { $0.id == older }))
        try await idle()
        tab.handle(.exited)
        XCTAssertTrue(tab.needsReconnect)
        await tab.start()
        XCTAssertTrue(tab.ready)
        XCTAssertEqual(tab.currentSessionID, older)
    }

    func testTabReportsNativeContextUsage() async throws {
        guard let exe = ProcessInfo.processInfo.environment["MOCAL_ZEROSTACK"] else {
            throw XCTSkip("MOCAL_ZEROSTACK not set")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("ctx")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = AgentSettings(executable: URL(fileURLWithPath: exe), dataDir: root.appendingPathComponent("data"),
                                     endpoint: "http://127.0.0.1:18999/v1", model: "stub")
        settings.contextWindow = 262_144
        let projectConfig = folder.appendingPathComponent(".zerostack")
        try FileManager.default.createDirectory(at: projectConfig, withIntermediateDirectories: true)
        try "[custom_providers.local]\nbase_url = \"http://127.0.0.1:1/v1\""
            .write(to: projectConfig.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let tab = ProjectTab(folder: folder, settings: { settings })
        defer { tab.close() }
        await tab.start()
        XCTAssertNil(tab.context, "unknown until the agent reports")
        tab.send("lang?")
        for _ in 0..<100 where tab.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(tab.items.contains { $0.text == "english_default=True" })
        tab.send("count?")
        for _ in 0..<100 where tab.busy || tab.context == nil { try await Task.sleep(for: .milliseconds(100)) }
        let c = try XCTUnwrap(tab.context)
        XCTAssertGreaterThan(c.used, 0)
        XCTAssertEqual(c.size, 262_144)
        XCTAssertFalse(c.compacting)
        tab.newChat()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(tab.context, "a new chat has no measurement yet")
    }

    func testPromptToolPermissionAndResume() async throws {
        guard let exe = ProcessInfo.processInfo.environment["MOCAL_ZEROSTACK"] else {
            throw XCTSkip("MOCAL_ZEROSTACK not set")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = AgentSettings(executable: URL(fileURLWithPath: exe), dataDir: root.appendingPathComponent("data"),
                                     endpoint: "http://127.0.0.1:18999/v1", model: "stub")

        let tab = ProjectTab(folder: folder, settings: { settings })
        await tab.start()
        XCTAssertTrue(tab.ready)
        tab.send("bash")                       // stub answers with a bash tool call
        for _ in 0..<100 where tab.permission == nil { try await Task.sleep(for: .milliseconds(100)) }
        let request = try XCTUnwrap(tab.permission, "guarded mode must ask before bash")
        tab.answer(request.options.first { $0.kind == "allow_once" })
        for _ in 0..<100 where tab.busy || tab.permission != nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(tab.busy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("out.txt").path))
        XCTAssertTrue(tab.items.contains { if case .tool(let a) = $0.kind { return a.status == "completed" } else { return false } })

        let outside = root.appendingPathComponent("outside")
        try "fixture".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("outside-link"), withDestinationURL: outside)
        tab.send("bash: /bin/sh -c 'echo inside > inside.txt && echo changed > outside-link'")
        for _ in 0..<100 where tab.permission == nil { try await Task.sleep(for: .milliseconds(100)) }
        let isolated = try XCTUnwrap(tab.permission)
        tab.answer(isolated.options.first { $0.kind == "allow_once" })
        for _ in 0..<100 where tab.busy {
            if let request = tab.permission { tab.answer(request.options.first { $0.kind == "allow_once" }) }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(tab.busy)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("inside.txt"), encoding: .utf8), "inside\n")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "fixture")

        tab.send("bash: echo denied > denied.txt")
        for _ in 0..<100 where tab.permission == nil { try await Task.sleep(for: .milliseconds(100)) }
        _ = try XCTUnwrap(tab.permission, "permission must precede the command")
        tab.stop()
        for _ in 0..<100 where tab.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(tab.busy)
        XCTAssertTrue(tab.items.contains { $0.text == "Stopped" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("denied.txt").path))

        let output = folder.appendingPathComponent("out.txt")
        try "edited after tool completion".write(to: output, atomically: true, encoding: .utf8)
        tab.send("fail-stream")
        for _ in 0..<100 where tab.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(tab.busy)
        XCTAssertTrue(tab.items.contains { $0.text.contains("Reply interrupted") })

        tab.send("recover-context")
        for _ in 0..<100 where tab.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(tab.busy)
        XCTAssertTrue(tab.items.contains { $0.text == "Context recovered" })
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "edited after tool completion")
        tab.close()

        let again = ProjectTab(folder: folder, settings: { settings })    // new process, same folder
        await again.start()
        XCTAssertTrue(again.ready)
        again.send("read:out.txt")
        for _ in 0..<100 where again.busy || again.items.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(again.history.first?.title, "bash", "the first message titles the stored conversation")
        XCTAssertTrue(again.items.contains { if case .user = $0.kind { return true } else { return false } }, "old chat replayed")
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "edited after tool completion")
        again.newChat()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(again.items.isEmpty)
        again.close()
    }
}

final class ContextUsageTests: XCTestCase {
    func testLabelsNeverInventAFigure() {
        XCTAssertEqual(contextLabel(nil), "Context: unknown")
        XCTAssertEqual(contextLabel(ContextUsage(used: 1234, size: 262_144)), "Context: 1,234 / 262,144 tokens")
        XCTAssertEqual(contextLabel(ContextUsage(used: 900, size: 262_144, compacting: false, estimated: true)),
                       "Context: ~900 / 262,144 tokens")
        XCTAssertEqual(contextLabel(ContextUsage(used: 250_000, size: 262_144, compacting: true)), "Compacting context…")
    }

    func testConfigEnablesCompactionOnlyWithTheEnginesRealLimit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = AgentSettings(executable: URL(fileURLWithPath: "/usr/bin/false"), dataDir: root,
                                     endpoint: "http://127.0.0.1:1/v1")
        let file = root.appendingPathComponent("config-low/config.toml")
        _ = try? settings.launch(folder: root)
        let plain = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(plain.contains("context_window"))
        XCTAssertFalse(plain.contains("compact_enabled"))
        settings.contextWindow = 262_144
        _ = try? settings.launch(folder: root)
        let sized = try String(contentsOf: root.appendingPathComponent("config-low-auto/config.toml"), encoding: .utf8)
        XCTAssertTrue(sized.contains("context_window = 262144"))
        XCTAssertTrue(sized.contains("compact_enabled = true"))
        XCTAssertFalse(sized.contains("reserve_tokens"), "native thresholds stay at the agent's defaults")
        XCTAssertTrue(sized.contains("compact_on_slowdown = true"), "Auto adapts to measured slowdowns")
        XCTAssertFalse(sized.contains("prefill_baseline_tps"), "no baseline until observed")
        settings.prefillBaselineTps = 667.4
        _ = try? settings.launch(folder: root)
        let seeded = try String(contentsOf: root.appendingPathComponent("config-low-auto/config.toml"), encoding: .utf8)
        XCTAssertTrue(seeded.contains("prefill_baseline_tps = 667"))
        _ = try? settings.launch(folder: root, contextChoice: .maximum)
        let max = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(max.contains("compact_on_slowdown = false"))
        XCTAssertFalse(max.contains("prefill_baseline_tps"))
        XCTAssertTrue(max.contains("context_window = 262144"))
        _ = try? settings.launch(folder: root, contextChoice: .tokens(65_536))
        let fixed = try String(contentsOf: root.appendingPathComponent("config-low-65536/config.toml"), encoding: .utf8)
        XCTAssertTrue(fixed.contains("context_window = 65536") && fixed.contains("compact_on_slowdown = false"))
    }
}

final class ActivityGroupingTests: XCTestCase {
    private func tool(_ id: String, _ status: String, _ title: String = "read") -> ChatItem {
        .init(kind: .tool(.init(id: id, title: title, status: status, output: "out-\(id)")))
    }

    func testRunsOfToolsAndThoughtsFoldIntoOneRowAndTextSplitsThem() {
        let items: [ChatItem] = [
            .init(kind: .user, text: "go"),
            .init(kind: .thought, text: "hmm"), tool("1", "completed"), tool("2", "completed"),
            .init(kind: .assistant, text: "partial"),
            tool("3", "failed"), tool("4", "running"),
        ]
        let rows = chatRows(items)
        XCTAssertEqual(rows.count, 4)
        guard case .activity(let first) = rows[1], case .activity(let second) = rows[3] else { return XCTFail("rows: \(rows)") }
        XCTAssertEqual(first.entries.count, 3, "thought and both tools in one group")
        XCTAssertEqual(second.entries.count, 2)
        XCTAssertEqual(rows.flatMap { r -> [UUID] in
            switch r { case .item(let i): [i.id]; case .activity(let g): g.entries.map(\.id) }
        }, items.map(\.id), "chronological order and no entry lost")
        XCTAssertEqual(first.tools.map(\.output), ["out-1", "out-2"], "details stay reachable")
    }

    func testFoldingHandlesEmptyMixedAndLongRuns() {
        XCTAssertEqual(chatRows([]), [])
        let text = ChatItem(kind: .assistant, text: "hi"), notice = ChatItem(kind: .notice, text: "n")
        XCTAssertEqual(chatRows([text, notice]), [.item(text), .item(notice)], "no empty group between texts")
        let long = (0..<2_048).map { $0 % 2 == 0 ? ChatItem(kind: .thought, text: "t\($0)") : tool("\($0)", "completed") }
        XCTAssertEqual(chatRows(long), [.activity(ActivityGroup(entries: long))], "a run at the end is kept")
        XCTAssertEqual(chatRows(long + [text] + [long[1]]),
                       [.activity(ActivityGroup(entries: long)), .item(text), .activity(ActivityGroup(entries: [long[1]]))])
        XCTAssertEqual(chatRows(long).first?.id, long[0].id, "the row keeps the id of its first entry")
    }

    func testSummariesStateCountsFailuresAndLiveWork() {
        let done = ActivityGroup(entries: (1...6).map { tool("\($0)", "completed") })
        XCTAssertEqual(done.summary(live: false), "Completed 6 actions")
        let failed = ActivityGroup(entries: [tool("1", "completed"), tool("2", "failed")])
        XCTAssertEqual(failed.failed, 1)
        XCTAssertEqual(failed.summary(live: false), "2 actions · 1 failed")
        let running = ActivityGroup(entries: [tool("1", "completed"), tool("2", "in_progress", "bash: make")])
        XCTAssertEqual(running.summary(live: true), "bash: make · 2 actions")
        XCTAssertEqual(running.summary(live: false), "2 actions · 1 not finished", "a stopped turn must not look complete")
        XCTAssertEqual(ActivityGroup(entries: [.init(kind: .thought, text: "x")]).summary(live: true), "Thinking…")
        XCTAssertEqual(ActivityGroup(entries: [.init(kind: .thought, text: "x")]).summary(live: false), "Thought")
    }
}

/// Real ZeroStack against the stub: the chosen level must reach the model request,
/// for that tab only, without losing the conversation on screen or in the agent.
@MainActor
final class ReasoningTests: XCTestCase {
    private func settle(_ tab: ProjectTab) async throws {
        for _ in 0..<150 where tab.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(tab.busy)
    }
    private func replies(_ tab: ProjectTab) -> [String] {
        tab.items.compactMap { if case .assistant = $0.kind { return $0.text } else { return nil } }
    }

    func testLevelsReachTheModelPerTabAndKeepTheConversation() async throws {
        guard let exe = ProcessInfo.processInfo.environment["MOCAL_ZEROSTACK"] else { throw XCTSkip("MOCAL_ZEROSTACK not set") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let one = root.appendingPathComponent("one"), two = root.appendingPathComponent("two")
        for d in [one, two] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }
        try "line".write(to: one.appendingPathComponent("out.txt"), atomically: true, encoding: .utf8)
        let settings = AgentSettings(executable: URL(fileURLWithPath: exe), dataDir: root.appendingPathComponent("data"),
                                     endpoint: "http://127.0.0.1:18999/v1", model: "stub")
        let a = ProjectTab(folder: one, settings: { settings }), b = ProjectTab(folder: two, settings: { settings })
        await a.start(); await b.start()
        XCTAssertTrue(a.ready && b.ready)

        a.send("effort?"); try await settle(a)
        XCTAssertEqual(replies(a), ["effort=low"], "the default level is Low")

        a.reasoning = .high                                   // chosen while idle, used by the next message
        a.send("effort?"); try await settle(a)
        XCTAssertEqual(replies(a), ["effort=low", "effort=high"])
        XCTAssertEqual(a.items.filter { if case .user = $0.kind { return true } else { return false } }.count, 2, "chat stays on screen")

        b.send("effort?"); try await settle(b)                // the other tab is unaffected
        XCTAssertEqual(replies(b), ["effort=low"])
        b.reasoning = .xhigh
        b.send("effort?"); try await settle(b)
        XCTAssertEqual(replies(b).last, "effort=xhigh")
        a.send("effort?"); try await settle(a)
        XCTAssertEqual(replies(a).last, "effort=high", "tab A keeps its own level")

        a.reasoning = .low
        a.send("effort?"); try await settle(a)
        XCTAssertEqual(replies(a).last, "effort=low")
        a.reasoning = .off
        a.send("count?"); try await settle(a)
        XCTAssertEqual(replies(a).last, "users=5", "after three restarts the agent still holds the 4 earlier turns")
        XCTAssertEqual(a.history.count, 1, "one stored conversation across all restarts")
        a.close(); b.close()
    }

    func testSwitchingLevelBeforeAnyMessageAndThoughtsAndToolRunsAreGrouped() async throws {
        guard let exe = ProcessInfo.processInfo.environment["MOCAL_ZEROSTACK"] else { throw XCTSkip("MOCAL_ZEROSTACK not set") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("p")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "line".write(to: folder.appendingPathComponent("out.txt"), atomically: true, encoding: .utf8)
        let settings = AgentSettings(executable: URL(fileURLWithPath: exe), dataDir: root.appendingPathComponent("data"),
                                     endpoint: "http://127.0.0.1:18999/v1", model: "stub")
        let tab = ProjectTab(folder: folder, settings: { settings })
        await tab.start()
        tab.reasoning = .xhigh                                // nothing stored yet: must still work
        tab.send("think"); try await settle(tab)
        XCTAssertEqual(replies(tab), ["effort=xhigh"])
        XCTAssertEqual(tab.reasoning, .xhigh)
        let rows = chatRows(tab.items)
        guard case .activity(let g) = rows[1] else { return XCTFail("thinking should be an activity row: \(rows)") }
        XCTAssertEqual(g.thoughtCount, 1)

        tab.send("multi"); try await settle(tab)
        let groups = chatRows(tab.items).compactMap { r -> ActivityGroup? in if case .activity(let g) = r { return g } else { return nil } }
        XCTAssertEqual(groups.last?.tools.count, 3, "three consecutive reads form one group")
        // Re-reading the same unchanged range must succeed.
        XCTAssertEqual(groups.last?.summary(live: false), "Completed 3 actions")
        tab.close()
    }
}

/// The macOS shell sandbox must run the installed toolchains the user already has,
/// keep everything else out, and say so plainly (no "install developer tools").
@MainActor
final class SandboxToolchainTests: XCTestCase {
    private func run(_ tab: ProjectTab, _ command: String) async throws -> String {
        let before = tab.items.count
        tab.send("bash: " + command)
        for _ in 0..<200 where tab.busy {
            if let r = tab.permission { tab.answer(r.options.first { $0.kind == "allow_once" }) }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(tab.busy)
        return tab.items.dropFirst(before).compactMap { i -> String? in
            if case .tool(let a) = i.kind { return a.output } else { return nil }
        }.joined(separator: "\n")
    }

    func testToolchainsWorkAndOutsideStaysBlockedWithAnExplanation() async throws {
        guard let exe = ProcessInfo.processInfo.environment["MOCAL_ZEROSTACK"] else { throw XCTSkip("MOCAL_ZEROSTACK not set") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.txt")
        try "do-not-leak".write(to: outside, atomically: true, encoding: .utf8)
        let settings = AgentSettings(executable: URL(fileURLWithPath: exe), dataDir: root.appendingPathComponent("data"),
                                     endpoint: "http://127.0.0.1:18999/v1", model: "stub")
        let tab = ProjectTab(folder: folder, settings: { settings })
        await tab.start()

        let py = try await run(tab, "/usr/bin/python3 -c 'print(6*7)'")
        XCTAssertTrue(py.contains("42"), "system python3 must run in the sandbox: \(py)")
        XCTAssertFalse(py.contains("xcode-select"), py)
        let git = try await run(tab, "git --version")
        XCTAssertTrue(git.contains("git version"), git)

        let hooks = folder.appendingPathComponent(".git/hooks")
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        for path in [".git/config", ".git/config.worktree", ".git/hooks/test"] {
            _ = try await run(tab, "echo fixture > " + path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path))
        }
        _ = try await run(tab, "echo fixture > .git/index.lock")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git/index.lock").path))
        _ = try await run(tab, "echo fixture > ordinary.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ordinary.txt").path))

        // A virtualenv inside the project is found first.
        let venv = folder.appendingPathComponent(".venv/bin")
        try FileManager.default.createDirectory(at: venv, withIntermediateDirectories: true)
        try "#!/bin/sh\necho project-python\n".write(to: venv.appendingPathComponent("python"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: venv.appendingPathComponent("python").path)
        let which = try await run(tab, "python")
        XCTAssertTrue(which.contains("project-python"), which)

        let blocked = try await run(tab, "cat '\(outside.path)'")
        XCTAssertFalse(blocked.contains("do-not-leak"), "files outside the project stay unreadable")
        XCTAssertTrue(blocked.contains("[Shell sandbox]"), "the agent is told this is a deliberate limit: \(blocked)")
        _ = try await run(tab, "echo changed > '\(outside.path)'")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "do-not-leak", "no writes outside the project")
        let net = try await run(tab, "/usr/bin/curl -s -m 3 http://127.0.0.1:18999/ -o /dev/null && echo NETWORK_OPEN || echo NETWORK_BLOCKED")
        XCTAssertTrue(net.contains("NETWORK_BLOCKED"), net)
        tab.close()
    }
}

final class LongHorizonConfigTests: XCTestCase {
    func testAgentLaunchConfiguresLongHorizonTurnsAndPlanningPrompt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("proj")
        let dataDir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var settings = AgentSettings(executable: URL(fileURLWithPath: "/usr/bin/true"),
                                     dataDir: dataDir,
                                     endpoint: "http://127.0.0.1:18080/v1",
                                     model: "qwen4")
        settings.contextWindow = 1_048_576
        let client = try settings.launch(folder: folder, reasoning: .low, contextChoice: .auto)
        client.terminate()

        let cfgDir = dataDir.appendingPathComponent("config-low-auto")
        let toml = try String(contentsOf: cfgDir.appendingPathComponent("config.toml"), encoding: .utf8)
        let prompt = try String(contentsOf: cfgDir.appendingPathComponent("mocal.md"), encoding: .utf8)
        XCTAssertTrue(prompt.contains(ReasoningLevel.low.guidance))
        XCTAssertEqual(Set(ReasoningLevel.allCases.map(\.guidance)).count, ReasoningLevel.allCases.count)
        XCTAssertFalse(prompt.contains("blocks repeated reads"))
        XCTAssertTrue(toml.contains("compact_on_slowdown = true"))
        XCTAssertTrue(toml.contains("mid_turn_compact_threshold = 0.80"))
        XCTAssertTrue(toml.contains("max_agent_turns = 0"), toml)
        XCTAssertTrue(toml.contains("deny_repeated_reads = false"), toml)
        for tool in ["todo_write", "session_note", "session_recall"] {
            XCTAssertTrue(prompt.contains(tool), prompt)
        }
    }
}
