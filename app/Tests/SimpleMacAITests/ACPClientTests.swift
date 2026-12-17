import XCTest
@testable import SimpleMacAI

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
        let engine = Engine(port: 18997)
        for _ in 0..<2 {
            await engine.start(executable: URL(fileURLWithPath: "/usr/bin/false"),
                               modelDir: dir, cacheDir: dir)
            guard case .failed = engine.state else {
                return XCTFail("An immediate engine exit must finish startup with a failure")
            }
        }
    }
}

/// End-to-end against a real ZeroStack binary and tests/support/stub_openai.py
/// (port 18999). Skipped unless SIMPLEMACAI_ZEROSTACK is set.
@MainActor
final class ProjectTabTests: XCTestCase {
    func testPromptToolPermissionAndResume() async throws {
        guard let exe = ProcessInfo.processInfo.environment["SIMPLEMACAI_ZEROSTACK"] else {
            throw XCTSkip("SIMPLEMACAI_ZEROSTACK not set")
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
