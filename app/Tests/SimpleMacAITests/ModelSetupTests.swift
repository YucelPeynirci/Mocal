import XCTest
import CryptoKit
@testable import SimpleMacAI

final class ModelChoiceTests: XCTestCase {
    private func manifest() -> Manifest {
        func m(_ id: String, _ role: String, _ ws: Double) -> Manifest.Model {
            .init(id: id, repo: "r/\(id)", revision: "x", role: role, license: "apache-2.0", working_set_gib: ws, files: [])
        }
        return Manifest(version: 1, models: [m("big", "model", 17.3), m("small", "model", 14.5), m("draft", "drafter", 0.8)])
    }
    private let gib: UInt64 = 1 << 30

    func testChoosesBestThatFitsCurrentHeadroom() {
        XCTAssertEqual(manifest().choose(availableBytes: 30 * gib)?.model.id, "big")
        XCTAssertEqual(manifest().choose(availableBytes: 17 * gib)?.model.id, "small")
    }
    func testSameHeadroomSameChoice() {
        // The decision depends only on usable headroom, never on installed memory.
        XCTAssertEqual(manifest().choose(availableBytes: 20 * gib)?.model.id, manifest().choose(availableBytes: 20 * gib)?.model.id)
    }
    func testReportsWhenNothingFits() throws {
        let c = try XCTUnwrap(manifest().choose(availableBytes: 8 * gib))
        XCTAssertEqual(c.model.id, "small")
        XCTAssertFalse(c.fits)
    }
    func testPinnedManifestParses() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../models/manifest.json").standardized
        let m = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        XCTAssertTrue(m.models.allSatisfy { $0.revision.count == 40 && $0.files.allSatisfy { $0.sha256.count == 64 } })
    }
}

/// Needs tests/support/range_server.py on 127.0.0.1:18998 serving a directory with
/// `blob.bin`; skipped unless SIMPLEMACAI_RANGE_DIR is set (the directory itself).
final class DownloaderTests: XCTestCase {
    func testResumeVerifyAndRejectCorruption() async throws {
        guard let dirPath = ProcessInfo.processInfo.environment["SIMPLEMACAI_RANGE_DIR"] else { throw XCTSkip("no range server") }
        let blob = try Data(contentsOf: URL(fileURLWithPath: dirPath).appendingPathComponent("blob.bin"))
        let good = SHA256.hash(data: blob).map { String(format: "%02x", $0) }.joined()
        func model(_ sha: String) -> Manifest.Model {
            .init(id: "t", repo: "r", revision: "v", role: "model", license: nil, working_set_gib: 0,
                  files: [.init(path: "blob.bin", size: Int64(blob.count), sha256: sha)])
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url: (Manifest.Model, Manifest.File) -> URL = { _, f in URL(string: "http://127.0.0.1:18998/\(f.path)")! }

        // The server cuts the first transfer short; the second call must resume and finish.
        let d = ModelDownloader(baseURL: url)
        do { try await d.fetch(model(good), into: root); XCTFail("expected truncated transfer to fail") } catch {}
        let part = root.appendingPathComponent("t/blob.bin.part")
        let partial = (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(partial, 0); XCTAssertLessThan(partial, Int64(blob.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("t/blob.bin").path))
        try await ModelDownloader(baseURL: url).fetch(model(good), into: root)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("t/blob.bin")), blob)

        // Wrong hash: discarded, never installed.
        let root2 = root.appendingPathComponent("bad")
        do { try await ModelDownloader(baseURL: url).fetch(model(String(repeating: "0", count: 64)), into: root2); XCTFail() }
        catch ModelSetupError.checksumMismatch {} catch { XCTFail("\(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root2.appendingPathComponent("t/blob.bin").path))
    }
}
