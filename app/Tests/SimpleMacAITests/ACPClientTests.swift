import XCTest
@testable import SimpleMacAI

final class HeadroomTests: XCTestCase {
    func testSampleReportsPlausibleValues() {
        let h = Headroom.sample()
        XCTAssertGreaterThan(h.availableBytes, 0)
        XCTAssertTrue([1, 2, 4].contains(h.pressure.rawValue))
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
        tab.close()

        let again = ProjectTab(folder: folder, settings: { settings })    // new process, same folder
        await again.start()
        XCTAssertTrue(again.ready)
        again.send("read:out.txt")
        for _ in 0..<100 where again.busy || again.items.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(again.history.first?.title, "bash", "the first message titles the stored conversation")
        XCTAssertTrue(again.items.contains { if case .user = $0.kind { return true } else { return false } }, "old chat replayed")
        again.newChat()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(again.items.isEmpty)
        again.close()
    }
}
