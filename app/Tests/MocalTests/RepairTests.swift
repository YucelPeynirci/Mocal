import CryptoKit
import XCTest
@testable import Mocal

final class RepairTests: XCTestCase {
    func testReleaseAuthentication() throws {
        let signer = Curve25519.Signing.PrivateKey()
        let digest = String(repeating: "a", count: 64)
        let signature = try signer.signature(for: Data(digest.utf8))
        let key = signer.publicKey.rawRepresentation
        XCTAssertTrue(UpdaterLogic.authenticated(digest, signature: signature, key: key))
        XCTAssertFalse(UpdaterLogic.authenticated(digest + "b", signature: signature, key: key))
        XCTAssertFalse(UpdaterLogic.authenticated(digest, signature: Data(), key: key))
        XCTAssertFalse(UpdaterLogic.authenticated(digest, signature: signature, key: Data()))
        XCTAssertFalse(UpdaterLogic.authenticated(digest, signature: signature,
                                                   key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
    }

    func testMinimumVersion() {
        let os = OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 1)
        for valid in ["14", "14.2", "14.2.1", "13.9.9"] {
            XCTAssertTrue(UpdaterLogic.supports(valid, on: os))
        }
        for invalid in [nil, "", "14.", "14.2.2", "14.3", "15", "-1", "14..1", "14.2.1.0", "14.a"] {
            XCTAssertFalse(UpdaterLogic.supports(invalid, on: os))
        }
    }

    @MainActor
    func testReplacementLockBusyRollbackAndSuccess() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let target = root.appendingPathComponent("Mocal.app")
        let backup = root.appendingPathComponent(".Mocal.previous")
        let lock = root.appendingPathComponent(".Mocal.install-lock")
        let staged = root.appendingPathComponent("new/Mocal.app")
        func makeApp(_ url: URL, _ marker: String) throws {
            try fm.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.mocal.app"], format: .xml, options: 0)
            try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
            try Data().write(to: url.appendingPathComponent(marker))
        }
        func has(_ url: URL, _ marker: String) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(marker).path) }
        try makeApp(target, "old")
        try makeApp(staged, "new")
        let store = Store(inertForTesting: true)
        store.setup = .ready
        let tab = ProjectTab(folder: root, settings: { .resolve() })
        store.tabs = [tab]
        let allowed = { store.canUpdate }
        XCTAssertTrue(allowed())
        tab.busy = true
        for busy in [true, false] {
            tab.busy = busy
            if !busy { try fm.createSymbolicLink(atPath: lock.path, withDestinationPath: "1") }
            do {
                try await AppUpdater.replace(staged, at: target, canReplace: allowed) { XCTFail() }
                XCTFail()
            } catch {}
            XCTAssertTrue(has(target, "old"))
            XCTAssertTrue(has(staged, "new"))
        }
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: lock.path), "1")
        try fm.removeItem(at: lock)
        // Left by an update that was killed: no process has this number.
        try fm.createSymbolicLink(atPath: lock.path, withDestinationPath: "2147483646")
        enum Failure: Error { case launch }
        do {
            try await AppUpdater.replace(staged, at: target, canReplace: allowed) {
                XCTAssertTrue(has(backup, "old"))
                XCTAssertTrue(has(target, "new"))
                throw Failure.launch
            }
            XCTFail()
        } catch Failure.launch {}
        XCTAssertTrue(has(target, "old"))
        XCTAssertFalse(AppDelegate.skipQuitConfirmation)
        XCTAssertFalse(fm.fileExists(atPath: backup.path))
        try makeApp(staged, "new")
        try await AppUpdater.replace(staged, at: target, canReplace: allowed) {
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: lock.path), String(getpid()))
            XCTAssertTrue(has(backup, "old"))
        }
        XCTAssertTrue(has(target, "new"))
        XCTAssertFalse(fm.fileExists(atPath: backup.path))
        XCTAssertThrowsError(try fm.destinationOfSymbolicLink(atPath: lock.path))
    }

    func testTableColumnAndInlineRuns() {
        let rows = Markdown.parse("| a | b | c |\n|---|---|---|\n| | x **y** | z |\n| a | | c |")[0].rows
        XCTAssertEqual(rows.map { $0.map { String($0.characters) } }, [["a","b","c"],["","x y","z"],["a","","c"]])
    }

    func testTokenCounts() {
        for value in [-1, true, 1.5, "3", 1e30] as [Any] { XCTAssertNil(ACPClient.tokenCount(value)) }
        XCTAssertEqual(ACPClient.tokenCount(0), 0)
        XCTAssertEqual(ACPClient.tokenCount(345), 345)
    }

    @MainActor
    func testExclusiveEndpointAndInheritance() async throws {
        let engine = Engine()
        let socket = try engine.reserveEndpoint()
        XCTAssertGreaterThan(engine.port, 0)
        XCTAssertThrowsError(try Engine(port: engine.port).reserveEndpoint())
        let child = Process()
        child.standardInput = socket
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import socket; s=socket.socket(fileno=0); assert s.getsockname()==('127.0.0.1',\(engine.port)); c=socket.create_connection(s.getsockname(),2); s.settimeout(2); s.accept()"]
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        XCTAssertThrowsError(try Engine(port: engine.port).reserveEndpoint())
    }

    @MainActor
    func testBundledListenerWithRealEngine() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let executable = env["MOCAL_TEST_ENGINE"], let model = env["MOCAL_TEST_MODEL"] else {
            throw XCTSkip("Specify a patched engine and a local model")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = Engine()
        defer { engine.stop() }
        for _ in 0..<2 {
            await engine.start(executable: URL(fileURLWithPath: executable),
                               modelDir: URL(fileURLWithPath: model), cacheDir: root)
            guard engine.state == .ready else { return XCTFail("Startup failed: \(engine.state)") }
            let window = await engine.contextWindow()
            XCTAssertNotNil(window)
            var request = URLRequest(url: URL(string: engine.endpoint + "/chat/completions")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"{"model":"local","messages":[{"role":"user","content":"Hello"}],"max_tokens":4}"#.utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            XCTAssertNotNil(json?["choices"])
            let stopped = await engine.stopForModelChange()
            XCTAssertTrue(stopped)
        }
    }

    @MainActor
    func testFailedConversationSwitchRestoresTranscript() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let exe = root.appendingPathComponent("agent")
        let stub = """
        #!/bin/sh
        for id in 1 2 3; do
            read -r request || exit 1
            echo '{"jsonrpc":"2.0","id":'"$id"',"result":{"sessionId":"original","sessions":[]}}'
        done
        for id in 4 5; do
            read -r request || exit 1
            echo '{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"partial"}}}}'
            echo '{"jsonrpc":"2.0","id":'"$id"',"error":{"code":-1,"message":"fixture failure"}}'
        done
        read -r request
        """
        try stub.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        let tab = ProjectTab(folder: root, settings: { AgentSettings(executable: exe, dataDir: root, endpoint: "http://127.0.0.1:1") })
        defer { tab.close() }
        await tab.start()
        XCTAssertTrue(tab.ready)
        tab.items = [.init(kind: .user, text: "preserved")]
        tab.handle(.usage(used: 42, size: 100, phase: "measured"))
        for open in [true, false] {
            if open { tab.open(.init(id: "missing", title: "", updatedAt: "")) }
            else { tab.newChat() }
            for _ in 0..<100 where tab.loadingConversation { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(tab.loadingConversation)
            tab.flushStream()
            XCTAssertEqual(tab.items.first?.text, "preserved")
            XCTAssertFalse(tab.items.contains { $0.text.contains("partial") })
            XCTAssertEqual(tab.currentSessionID, "original")
            XCTAssertEqual(tab.context?.used, 42)
        }
    }
}
