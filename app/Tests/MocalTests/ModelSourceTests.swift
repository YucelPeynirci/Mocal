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

    func testRepositoryMetadataAcceptsTiktokenModelCheckpoints() throws {
        let gitOID = String(repeating: "a", count: 40)
        let lfsOID = String(repeating: "b", count: 64)
        let entries: [ModelSource.Entry] = [
            .init(type: "file", path: "config.json", size: 100, oid: gitOID, lfs: nil),
            .init(type: "file", path: "model-00001-of-00007.safetensors", size: 1_000, oid: gitOID, lfs: .init(oid: lfsOID)),
            .init(type: "file", path: "tiktoken.model", size: 4_827_458, oid: gitOID, lfs: .init(oid: lfsOID)),
            .init(type: "file", path: "tokenizer_config.json", size: 7_334, oid: gitOID, lfs: nil),
        ]
        let files = try ModelSource.modelFiles(entries)
        XCTAssertEqual(files.map(\.path), ["config.json", "model-00001-of-00007.safetensors", "tiktoken.model", "tokenizer_config.json"])
        // Missing both tokenizer.json and tiktoken.model must be rejected.
        XCTAssertThrowsError(try ModelSource.modelFiles(entries.filter { $0.path != "tiktoken.model" }))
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

    func testRepositoryOrShorthandAcceptsURLAndOwnerRepo() {
        XCTAssertEqual(ModelSource.repositoryOrShorthand("https://huggingface.co/mlx-community/Qwen4-35B-A3B-4bit"), "mlx-community/Qwen4-35B-A3B-4bit")
        XCTAssertEqual(ModelSource.repositoryOrShorthand("mlx-community/Qwen4-35B-A3B-4bit"), "mlx-community/Qwen4-35B-A3B-4bit")
        XCTAssertNil(ModelSource.repositoryOrShorthand("qwen4"))
        XCTAssertNil(ModelSource.repositoryOrShorthand("a/b/c"))
        XCTAssertNil(ModelSource.repositoryOrShorthand("../bad"))
    }

    func testParseSearchResultsFiltersPrivateAndGatedModels() throws {
        let json = """
        [
          {"id": "mlx-community/Qwen4-35B-A3B-4bit", "downloads": 4200, "likes": 30, "tags": ["mlx"], "private": false, "gated": false},
          {"id": "org/private-model", "downloads": 100, "private": true, "gated": false},
          {"id": "org/gated-bool", "downloads": 100, "private": false, "gated": true},
          {"id": "org/gated-manual", "downloads": 100, "private": false, "gated": "manual"},
          {"id": "lmstudio-community/Qwen4-35B-A3B-MLX-4bit", "downloads": 900, "likes": 12, "tags": ["mlx"]}
        ]
        """
        let results = try ModelSource.parseSearchResults(Data(json.utf8))
        XCTAssertEqual(results.map(\.repo), [
            "mlx-community/Qwen4-35B-A3B-4bit",
            "lmstudio-community/Qwen4-35B-A3B-MLX-4bit"
        ])
        XCTAssertEqual(results[0].name, "Qwen4-35B-A3B-4bit")
        XCTAssertEqual(results[0].author, "mlx-community")
    }

    func testSupportedConfigAcceptsGeneralMLXModelsAndTextConfig() {
        for modelType in ["qwen4_moe", "qwen3", "qwen3_moe", "llama", "mistral", "gemma3", "lfm2", "mixtral", "phi3"] {
            XCTAssertTrue(ModelSource.isSupportedConfig(Data("{\"model_type\":\"\(modelType)\"}".utf8)), modelType)
        }
        XCTAssertTrue(ModelSource.isSupportedConfig(Data("{\"model_type\":\"gemma3\",\"text_config\":{\"model_type\":\"gemma3_text\"}}".utf8)))
        XCTAssertFalse(ModelSource.isSupportedConfig(Data("{\"model_type\":\"whisper\"}".utf8)))
    }

    func testModelFitClassifiesByPhysicalMemory() {
        let small = Manifest.Model(
            repo: "mlx/qwen4-small", revision: "1111111111111111111111111111111111111111",
            license: nil, min_working_set_gib: 4,
            files: [.init(path: "model.safetensors", size: 10 * (1 << 30), sha256: "a")],
            experimental: true
        )
        let medium = Manifest.Model(
            repo: "mlx/qwen4-35b", revision: "2222222222222222222222222222222222222222",
            license: nil, min_working_set_gib: 7,
            files: [.init(path: "model.safetensors", size: 28 * (1 << 30), sha256: "b")],
            experimental: true
        )
        let huge = Manifest.Model(
            repo: "mlx/qwen4-huge", revision: "3333333333333333333333333333333333333333",
            license: nil, min_working_set_gib: 40,
            files: [.init(path: "model.safetensors", size: 160 * (1 << 30), sha256: "c")],
            experimental: true
        )
        let ram32: UInt64 = 32 * (1 << 30)
        XCTAssertEqual(ModelFit.assess(model: small, physicalBytes: ram32), .fitsWell)
        XCTAssertEqual(ModelFit.assess(model: medium, physicalBytes: ram32), .fitsWithOffload)
        XCTAssertEqual(ModelFit.assess(model: huge, physicalBytes: ram32), .tooLarge)
        XCTAssertEqual(ModelFit.estimatedMinWorkingSetGiB(totalBytes: 28 * (1 << 30)), 7)
    }

    func testModelLibraryPersistsAndRemovesInstalledOptionalModels() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mocal-lib-\(UUID().uuidString)", isDirectory: true)
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let model = Manifest.Model(
            repo: "mlx-community/Qwen4-test", revision: "abcdef0123456789abcdef0123456789abcdef01",
            license: nil, min_working_set_gib: 6,
            files: [.init(path: "config.json", size: 4, sha256: "deadbeef")],
            experimental: true
        )
        let modelDir = ModelDownloader.directory(of: model, in: modelsDir)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data("test".utf8).write(to: modelDir.appendingPathComponent("config.json"))

        let cacheDir = root.appendingPathComponent("experimental-cache/\(model.directoryName)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try Data("kv".utf8).write(to: cacheDir.appendingPathComponent("chunk.bin"))

        let added = ModelLibrary.add(model, in: modelsDir)
        XCTAssertEqual(added.map(\.directoryName), [model.directoryName])
        XCTAssertEqual(ModelLibrary.load(in: modelsDir).map(\.directoryName), [model.directoryName])

        // An edited library cannot point "Delete" at a folder outside the models.
        let outside = Manifest.Model(repo: "a/b", revision: "x/../../victim", license: nil, min_working_set_gib: 6,
                                     files: model.files, experimental: true)
        let victim = root.appendingPathComponent("victim", isDirectory: true)
        for dir in [victim, modelsDir.appendingPathComponent("experiment-a@b@x", isDirectory: true)] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("test".utf8).write(to: victim.appendingPathComponent("config.json"))
        XCTAssertTrue(ModelDownloader.isInstalled(outside, in: modelsDir))
        try ModelLibrary.save([model, outside], in: modelsDir)
        XCTAssertEqual(ModelLibrary.load(in: modelsDir).map(\.directoryName), [model.directoryName])

        let afterRemove = try ModelLibrary.remove(model, in: modelsDir, supportRoot: root)
        XCTAssertTrue(afterRemove.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: modelDir.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDir.path))
    }

    func testSessionModelStorePersistsPerSessionModelID() {
        let suite = "mocal-session-model-test-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { XCTFail("No suite"); return }
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SessionModelStore(defaults: defaults)
        XCTAssertNil(store.modelID(for: "sess-1"))
        store.setModelID("experiment-foo@1234", for: "sess-1")
        XCTAssertEqual(store.modelID(for: "sess-1"), "experiment-foo@1234")
        XCTAssertNil(store.modelID(for: "sess-2"))
        store.setModelID(nil, for: "sess-1")
        XCTAssertNil(store.modelID(for: "sess-1"))
    }
}
