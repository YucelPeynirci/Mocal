import XCTest
@testable import Mocal

final class UXTests: XCTestCase {
    func testDefaultDiskKVCacheLimitIs20GB() {
        XCTAssertEqual(Engine.defaultSsdCacheLimitGiB, 20)
        XCTAssertTrue(Engine.ssdCacheLimitOptionsGiB.contains(20))
        XCTAssertTrue(Engine.ssdCacheLimitOptionsGiB.contains(0))
        XCTAssertEqual(MocalSettings.limitLabel(20), "20 GB (Default)")
        XCTAssertEqual(MocalSettings.limitLabel(0), "Unlimited")
        XCTAssertEqual(MocalSettings.limitLabel(40), "40 GB")
    }

    func testDiskUsageMeasuresAndClearsKVCachePreservingTelemetry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mocal-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let chunks = dir.appendingPathComponent("chunks", isDirectory: true)
        let boundaries = dir.appendingPathComponent("boundaries", isDirectory: true)
        try FileManager.default.createDirectory(at: chunks, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: boundaries, withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 16_384).write(to: chunks.appendingPathComponent("c1.bin"))
        try Data(repeating: 0xCD, count: 8_192).write(to: boundaries.appendingPathComponent("b1.bin"))
        let telemetry = dir.appendingPathComponent("telemetry.jsonl")
        try Data("{\"ok\":true}\n".utf8).write(to: telemetry)

        let before = DiskUsage.directoryBytes(at: dir)
        XCTAssertGreaterThanOrEqual(before, 24_576)

        try DiskUsage.clearKVCache(at: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: chunks.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: boundaries.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: telemetry.path))
        let after = DiskUsage.directoryBytes(at: dir)
        XCTAssertLessThan(after, before)
    }

    func testTabLabelsDisambiguateDuplicateLeafNames() {
        let a = URL(fileURLWithPath: "/Users/test/work/app")
        let b = URL(fileURLWithPath: "/Users/test/personal/app")
        let c = URL(fileURLWithPath: "/Users/test/docs")
        let labels = TabLabels.displayNames(for: [a, b, c])
        XCTAssertEqual(labels[a], "work/app")
        XCTAssertEqual(labels[b], "personal/app")
        XCTAssertEqual(labels[c], "docs")
    }

    func testDownloadProgressETAFormatting() {
        XCTAssertNil(DownloadProgress.etaText(remainingBytes: 0, rateBytesPerSec: 1_000_000))
        XCTAssertNil(DownloadProgress.etaText(remainingBytes: 1_000_000, rateBytesPerSec: nil))
        XCTAssertNil(DownloadProgress.etaText(remainingBytes: 1_000_000, rateBytesPerSec: 500))
        XCTAssertEqual(DownloadProgress.etaText(remainingBytes: 2_000_000, rateBytesPerSec: 1_000_000), "a few seconds left")
        XCTAssertEqual(DownloadProgress.etaText(remainingBytes: 30_000_000, rateBytesPerSec: 1_000_000), "~30s left")
        XCTAssertEqual(DownloadProgress.etaText(remainingBytes: 600_000_000, rateBytesPerSec: 1_000_000), "~10 min left")
        XCTAssertEqual(DownloadProgress.etaText(remainingBytes: 7_200_000_000, rateBytesPerSec: 1_000_000), "~2h left")
        XCTAssertEqual(DownloadProgress.etaText(remainingBytes: 5_400_000_000, rateBytesPerSec: 1_000_000), "~1h 30m left")
    }

    func testTransferMeterComputesSmoothedRate() {
        let meter = TransferMeter()
        let t0 = Date(timeIntervalSince1970: 1000)
        // Reset baseline at t0
        XCTAssertNil(meter.record(delta: 0, now: t0))
        // Too soon (< 0.5s)
        XCTAssertNil(meter.record(delta: 100_000, now: t0.addingTimeInterval(0.2)))
        // After 1.0s total with 1_000_000 bytes
        let rate1 = meter.record(delta: 900_000, now: t0.addingTimeInterval(1.0))
        XCTAssertNotNil(rate1)
        XCTAssertEqual(rate1 ?? 0, 1_000_000, accuracy: 1_000)
        // Next 1.0s at 2_000_000 B/s -> EWMA = 0.7 * 1M + 0.3 * 2M = 1.3M
        let rate2 = meter.record(delta: 2_000_000, now: t0.addingTimeInterval(2.0))
        XCTAssertEqual(rate2 ?? 0, 1_300_000, accuracy: 1_000)
    }

    func testDownloadProgressIsShownAboutTenTimesASecond() {
        let meter = TransferMeter()
        let t0 = Date(timeIntervalSince1970: 1000)
        let shown = (0..<1_000).filter { meter.shouldShow(delta: 1, now: t0.addingTimeInterval(Double($0) / 1_000)) }.count
        XCTAssertTrue((9...10).contains(shown), "\(shown) updates in one second")
        XCTAssertTrue(meter.shouldShow(delta: -5, now: t0.addingTimeInterval(1)), "a correction is never held back")
        XCTAssertFalse(meter.shouldShow(delta: 1, now: t0.addingTimeInterval(1.05)))
        XCTAssertTrue(meter.shouldShow(delta: 1, now: t0), "a clock set back must not freeze the progress")
    }

    func testContextLabelWithChoice() {
        XCTAssertEqual(contextLabel(nil, choice: .auto), "Context: Auto")
        XCTAssertEqual(contextLabel(nil, choice: .maximum), "Context: Max")
        XCTAssertEqual(contextLabel(nil, choice: .tokens(65_536)), "Context: 64K")
        XCTAssertEqual(contextLabel(ContextUsage(used: 1200, size: 1_048_576), choice: .auto), "Context: 1,200 / 1,048,576 (Auto)")
        XCTAssertEqual(contextLabel(ContextUsage(used: 1200, size: 65_536, compacting: true), choice: .tokens(65_536)), "Compacting context…")
    }

    @MainActor
    func testFriendlyErrorTranslatesRPCErrors() {
        XCTAssertTrue(ProjectTab.friendlyError(ACPClient.RPCError(description: "agent exited")).contains("disconnected"))
        XCTAssertTrue(ProjectTab.friendlyError(ACPClient.RPCError(description: "agent not running")).contains("Reconnect"))
    }

    func testJSONParserRejectsExcessiveNestingDepth() {
        let deep = String(repeating: "[", count: 200) + String(repeating: "]", count: 200)
        XCTAssertNil(JSONParser.parse(Data(deep.utf8)))
        let ok = String(repeating: "[", count: 10) + "1" + String(repeating: "]", count: 10)
        XCTAssertNotNil(JSONParser.parse(Data(ok.utf8)))
    }

    func testCacheUsageSummaryUsesConsistentUnits() {
        XCTAssertEqual(MocalSettings.usageSummary(usedBytes: 0, limitGiB: 20), "Zero KB / 20 GB")
        XCTAssertTrue(MocalSettings.usageSummary(usedBytes: 1_073_741_824, limitGiB: 20).hasSuffix("/ 20 GB"))
        XCTAssertTrue(MocalSettings.usageSummary(usedBytes: 1_073_741_824, limitGiB: 0).hasSuffix("(Unlimited)"))
    }
}
