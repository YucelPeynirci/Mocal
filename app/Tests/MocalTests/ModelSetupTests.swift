import XCTest
import CryptoKit
@testable import Mocal

final class ReadinessTests: XCTestCase {
    private let gib: UInt64 = 1 << 30
    private func model(_ ws: Double = 17.3) -> Manifest.Model {
        .init(repo: "r/m", revision: "0123456789abcdef", license: "apache-2.0", min_working_set_gib: ws, files: [])
    }

    func testDiskShortfall() {
        XCTAssertEqual(Readiness.diskShortfall(remaining: 30 << 30, free: 100 << 30), 0)
        XCTAssertEqual(Readiness.diskShortfall(remaining: 30 << 30, free: 20 << 30), 12 << 30)
    }
    func testInferenceDependsOnLiveHeadroomNotInstalledTiers() {
        // Same usable headroom gives the same answer on a 32 GB and a 128 GB Mac.
        for physical in [32 * gib, 128 * gib] {
            XCTAssertEqual(Readiness.inference(model: model(), availableBytes: 24 * gib, physicalBytes: physical), .ok)
            if case .notNow = Readiness.inference(model: model(), availableBytes: 10 * gib, physicalBytes: physical) {} else { XCTFail() }
        }
    }
    func testNeverWhenWorkingSetCannotFitPhysicalMemory() {
        if case .never = Readiness.inference(model: model(), availableBytes: 12 * gib, physicalBytes: 16 * gib) {} else { XCTFail() }
    }
    func testEightGiBAdmissionDependsOnLiveHeadroomAndKernelPressure() {
        let checkpoint = model(6)
        for physical in [8 * gib, 32 * gib] {
            XCTAssertEqual(Readiness.inference(model: checkpoint, availableBytes: 7 * gib,
                                               physicalBytes: physical), .ok)
            XCTAssertEqual(Readiness.inference(model: checkpoint, availableBytes: 6 * gib,
                                               physicalBytes: physical), .notNow(needed: 7 * gib, available: 6 * gib))
            XCTAssertEqual(Readiness.inference(model: checkpoint, availableBytes: 7 * gib,
                                               physicalBytes: physical, pressure: .critical), .criticalPressure)
        }
    }
    func testModelIsNeverSwitched() {
        // Every outcome refers to the same model; there is no alternative to fall back to.
        XCTAssertEqual(model().directoryName, "m-01234567")
    }
    func testPinnedManifestParses() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../release/model-manifest.json").standardized
        let m = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        XCTAssertEqual(m.model.repo, "mlx-community/Qwen4-35B-A3B-oQ3e-mtp")
        XCTAssertEqual(m.model.revision.count, 40)
        XCTAssertTrue(m.model.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 })
        XCTAssertTrue(m.model.files.contains { $0.path == "config.json" })
        XCTAssertGreaterThan(m.model.totalBytes, 20 << 30)
    }

    /// The engine rewrites weight files once; only their header size may change.
    func testWeightsRewrittenByTheEngineStayInstalled() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let size: Int64 = 1 << 20
        func weights(header: Int, data: Int64) -> Data {
            var json = Data(#"{"a":{"dtype":"U8","shape":[1],"data_offsets":[0,\#(size - 1024)]}}"#.utf8)
            json.append(Data(repeating: 32, count: header - 8 - json.count))
            return withUnsafeBytes(of: UInt64(json.count).littleEndian) { Data($0) } + json + Data(count: Int(data))
        }
        func installed(_ path: String, _ content: Data) throws -> Bool {
            let model = Manifest.Model(repo: "r/t", revision: "v", license: nil, min_working_set_gib: 0,
                                       files: [.init(path: path, size: size, sha256: "")])
            let dir = ModelDownloader.directory(of: model, in: root)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try content.write(to: dir.appendingPathComponent(path))
            let result = ModelDownloader.isInstalled(model, in: root)
            XCTAssertEqual(ModelDownloader.remainingBytes(of: model, in: root), result ? 0 : size)
            return result
        }
        XCTAssertTrue(try installed("a.safetensors", weights(header: 1024, data: size - 1024)))
        XCTAssertTrue(try installed("a.safetensors", weights(header: 16_384, data: size - 1024)))
        XCTAssertFalse(try installed("a.safetensors", weights(header: 16_384, data: size - 1025)), "truncated")
        XCTAssertFalse(try installed("a.safetensors", weights(header: 100_000, data: size - 1024)))
        XCTAssertFalse(try installed("a.safetensors", Data(count: Int(size) + 16_384)), "no header")
        XCTAssertFalse(try installed("config.json", Data(count: Int(size) + 1)))
    }
}

/// Needs tests/support/range_server.py on 127.0.0.1:18998 serving a directory with
/// `blob.bin`; skipped unless MOCAL_RANGE_DIR is set (the directory itself).
final class DownloaderTests: XCTestCase {
    func testResumeVerifyAndRejectCorruption() async throws {
        guard let dirPath = ProcessInfo.processInfo.environment["MOCAL_RANGE_DIR"] else { throw XCTSkip("no range server") }
        let blob = try Data(contentsOf: URL(fileURLWithPath: dirPath).appendingPathComponent("blob.bin"))
        let good = SHA256.hash(data: blob).map { String(format: "%02x", $0) }.joined()
        func model(_ sha: String) -> Manifest.Model {
            .init(repo: "r/t", revision: "v", license: nil, min_working_set_gib: 0,
                  files: [.init(path: "blob.bin", size: Int64(blob.count), sha256: sha)])
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url: (Manifest.Model, Manifest.File) -> URL = { _, f in URL(string: "http://127.0.0.1:18998/\(f.path)")! }

        // The server cuts the first transfer short; the second call must resume and finish.
        let d = ModelDownloader(baseURL: url)
        do { try await d.fetch(model(good), into: root); XCTFail("expected truncated transfer to fail") } catch {}
        let part = root.appendingPathComponent("t-v/blob.bin.part")
        let partial = (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(partial, 0); XCTAssertLessThan(partial, Int64(blob.count))
        XCTAssertFalse(ModelDownloader.isInstalled(model(good), in: root))
        XCTAssertEqual(ModelDownloader.remainingBytes(of: model(good), in: root), Int64(blob.count) - partial)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("t-v/blob.bin").path))
        try await d.fetch(model(good), into: root)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("t-v/blob.bin")), blob)
        XCTAssertTrue(ModelDownloader.isInstalled(model(good), in: root))

        let restart = root.appendingPathComponent("restart")
        let restartPart = restart.appendingPathComponent("t-v/blob.bin.part")
        try FileManager.default.createDirectory(at: restartPart.deletingLastPathComponent(), withIntermediateDirectories: true)
        try blob.prefix(Int(partial)).write(to: restartPart)
        let restartedDownload = ModelDownloader { _, f in
            URL(string: "http://127.0.0.1:18998/\(f.path)?ignore-range")!
        }
        let byteChanges = Counter()
        restartedDownload.onBytes = { _ = byteChanges.add($0) }
        try await restartedDownload.fetch(model(good), into: restart)
        XCTAssertEqual(try Data(contentsOf: restart.appendingPathComponent("t-v/blob.bin")), blob)
        XCTAssertEqual(partial + byteChanges.add(0), Int64(blob.count))

        // A cancelled download throws and installs nothing.
        let root3 = root.appendingPathComponent("cancel")
        let task = Task { try await ModelDownloader(baseURL: url).fetch(model(good), into: root3) }
        task.cancel()
        do { try await task.value; XCTFail("cancelled fetch must not succeed") } catch {}
        XCTAssertFalse(ModelDownloader.isInstalled(model(good), in: root3))

        var gitBlob = Data("blob \(blob.count)\0".utf8)
        gitBlob.append(blob)
        let oid = Insecure.SHA1.hash(data: gitBlob).map { String(format: "%02x", $0) }.joined()
        let experiment = Manifest.Model(repo: "r/t", revision: "v", license: nil, min_working_set_gib: 6,
                                        files: [.init(path: "blob.bin", size: Int64(blob.count),
                                                      sha256: "", gitBlobOID: oid)], experimental: true)
        try await ModelDownloader(baseURL: url).fetch(experiment, into: root)
        XCTAssertTrue(ModelDownloader.isInstalled(experiment, in: root))

        // Wrong hash: discarded, never installed.
        let root2 = root.appendingPathComponent("bad")
        do { try await ModelDownloader(baseURL: url).fetch(model(String(repeating: "0", count: 64)), into: root2); XCTFail() }
        catch ModelSetupError.checksumMismatch {} catch { XCTFail("\(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root2.appendingPathComponent("t-v/blob.bin").path))
    }

    func testRetryClassification() {
        XCTAssertTrue(DownloadRetry.isTransient(URLError(.networkConnectionLost)))
        XCTAssertTrue(DownloadRetry.isTransient(URLError(.notConnectedToInternet)))
        XCTAssertTrue(DownloadRetry.isTransient(ModelSetupError.badStatus(503)))
        XCTAssertFalse(DownloadRetry.isTransient(ModelSetupError.badStatus(404)))
        XCTAssertFalse(DownloadRetry.isTransient(ModelSetupError.checksumMismatch("x")))
        XCTAssertFalse(DownloadRetry.isTransient(ModelSetupError.insufficientDisk(needed: 1, free: 0)))
        XCTAssertEqual(DownloadRetry.delay(attempt: 1), .seconds(2))
        XCTAssertEqual(DownloadRetry.delay(attempt: 3), .seconds(8))
        XCTAssertEqual(DownloadRetry.delay(attempt: 50), .seconds(60))
    }

    func testInsufficientDiskMessageFormatsSubGiBShortfall() {
        let msg = ModelSetupError.insufficientDisk(needed: 500_000_000, free: 2_000_000_000).description
        XCTAssertFalse(msg.contains("0 GiB"))
        XCTAssertTrue(msg.contains("MB"))
        XCTAssertTrue(msg.contains("GB"))
    }

    func testLegacyDataIsRenamedOnceAndNeverOverwritten() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let old = base.appendingPathComponent(LegacyMigration.oldDirectory)
        try fm.createDirectory(at: old.appendingPathComponent("models"), withIntermediateDirectories: true)
        try Data("w".utf8).write(to: old.appendingPathComponent("models/weights"))
        XCTAssertTrue(LegacyMigration.moveSupport(base: base))
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("Mocal/models/weights").path))
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertFalse(LegacyMigration.moveSupport(base: base))
        // An existing new directory is never replaced.
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        XCTAssertFalse(LegacyMigration.moveSupport(base: base))
        XCTAssertTrue(fm.fileExists(atPath: old.path))
    }

    func testLegacySymlinkIsRefused() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let target = base.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: base.appendingPathComponent(LegacyMigration.oldDirectory), withDestinationURL: target)
        XCTAssertFalse(LegacyMigration.moveSupport(base: base))
    }

    func testLegacyDefaultsCopyOnlyIntoEmptyKeys() {
        let d = UserDefaults(suiteName: "mocal.test.\(UUID().uuidString)")!
        d.set(["/keep"], forKey: "recentFolders")
        LegacyMigration.copyDefaults(from: ["recentFolders": ["/old"], "openFolders": ["/a"]], to: d)
        XCTAssertEqual(d.stringArray(forKey: "recentFolders"), ["/keep"])
        XCTAssertEqual(d.stringArray(forKey: "openFolders"), ["/a"])
    }
}

final class SetupProgressTests: XCTestCase {
    /// Regression: after the first file's checksum check the screen stayed on
    /// "Checking the download…" for the rest of the transfer.
    func testBytesResumeProgressAfterVerifying() {
        let s = Store.Setup.afterBytes(.verifying(received: 10, total: 100), received: 20, total: 100)
        XCTAssertEqual(s, .downloading(received: 20, total: 100))
        XCTAssertEqual(Store.Setup.afterBytes(.ready, received: 20, total: 100), .ready)
    }
}
