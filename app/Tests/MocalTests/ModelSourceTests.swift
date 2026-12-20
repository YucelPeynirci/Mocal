import XCTest
@testable import Mocal

final class ModelSourceTests: XCTestCase {
    func testOnlyPublicRepositoryPageURLsAreAccepted() throws {
        XCTAssertEqual(try ModelSource.repository(" https://huggingface.co/mlx-community/model-4bit/ "), "mlx-community/model-4bit")
        for url in ["https://huggingface.co.evil.test/owner/model", "http://huggingface.co/owner/model",
                    "https://huggingface.co/owner/model/resolve/main", "https://huggingface.co/owner/%2e%2e",
                    "https://user@huggingface.co/owner/model"] {
            XCTAssertThrowsError(try ModelSource.repository(url))
        }
    }

    func testRepositoryMetadataSelectsOnlyVerifiedModelFiles() throws {
        let gitOID = String(repeating: "a", count: 40)
        let lfsOID = String(repeating: "b", count: 64)
        let entries: [ModelSource.Entry] = [
            .init(type: "file", path: "config.json", size: 100, oid: gitOID, lfs: nil),
            .init(type: "file", path: "model.safetensors", size: 1_000, oid: gitOID, lfs: .init(oid: lfsOID)),
            .init(type: "file", path: "tokenizer.json", size: 200, oid: gitOID, lfs: nil),
            .init(type: "file", path: "encode.py", size: 100, oid: gitOID, lfs: nil),
            .init(type: "file", path: "../outside.json", size: 100, oid: gitOID, lfs: nil)
        ]
        let files = try ModelSource.modelFiles(entries)
        XCTAssertEqual(files.map(\.path), ["config.json", "model.safetensors", "tokenizer.json"])
        XCTAssertEqual(files[0].gitBlobOID, gitOID)
        XCTAssertEqual(files[1].sha256, lfsOID)
        XCTAssertNil(files[1].gitBlobOID)
        XCTAssertThrowsError(try ModelSource.modelFiles(Array(entries.dropFirst())))
    }

    func testPrefillAndDecodeUseEngineMeasurements() {
        let result = InferencePerformance(.init(recomputed_tokens: 500, prefill_ms: 250,
                                               decode_tok_s: 40, completion_tokens: 9, cancelled: false))
        XCTAssertEqual(result.prefill, 2_000)
        XCTAssertEqual(result.decode, 40)
        let reused = InferencePerformance(.init(recomputed_tokens: 0, prefill_ms: 1,
                                               decode_tok_s: 0, completion_tokens: 1, cancelled: false))
        XCTAssertNil(reused.prefill)
        XCTAssertNil(reused.decode)
    }
}
