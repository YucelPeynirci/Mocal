import Foundation
import CryptoKit

/// Pinned checkpoints (models/manifest.json): revision, sizes and SHA-256 per file.
struct Manifest: Codable {
    struct File: Codable { let path: String; let size: Int64; let sha256: String }
    struct Model: Codable {
        let id: String, repo: String, revision: String, role: String
        let license: String?
        let working_set_gib: Double
        let files: [File]
        var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    }
    let version: Int
    let models: [Model]

    /// Chooses by what the system can give *now*, not by installed memory: the
    /// best-quality model whose working set plus a reserve fits the available
    /// headroom. If none fits, the smallest is returned with `fits == false`
    /// so the caller can explain instead of starting inference that would thrash.
    func choose(availableBytes: UInt64, reserveBytes: UInt64 = 1_610_612_736) -> (model: Model, drafter: Model?, fits: Bool)? {
        let bases = models.filter { $0.role == "model" }.sorted { $0.working_set_gib > $1.working_set_gib }
        let drafter = models.first { $0.role == "drafter" }
        let gib = 1_073_741_824.0
        for m in bases where (m.working_set_gib + (drafter?.working_set_gib ?? 0)) * gib + Double(reserveBytes) <= Double(availableBytes) {
            return (m, drafter, true)
        }
        guard let smallest = bases.last else { return nil }
        return (smallest, drafter, false)
    }
}

enum ModelSetupError: Error, CustomStringConvertible {
    case insufficientDisk(needed: Int64, free: Int64)
    case badStatus(Int)
    case sizeMismatch(String)
    case checksumMismatch(String)
    var description: String {
        switch self {
        case .insufficientDisk(let n, let f): return "Not enough disk space: need \(n >> 30) GiB, have \(f >> 30) GiB."
        case .badStatus(let c): return "Download failed (HTTP \(c))."
        case .sizeMismatch(let p): return "Size mismatch for \(p)."
        case .checksumMismatch(let p): return "Checksum mismatch for \(p); file discarded."
        }
    }
}

/// Resumable, verified downloader. Files are written as `<name>.part` and renamed
/// only after size and SHA-256 match the manifest, so an interrupted or corrupted
/// download can never be mistaken for a complete model.
final class ModelDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let baseURL: (Manifest.Model, Manifest.File) -> URL
    private var session: URLSession!
    private var handle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private var status = 0
    var onBytes: (@Sendable (Int64) -> Void)?

    init(baseURL: @escaping (Manifest.Model, Manifest.File) -> URL = ModelDownloader.huggingFace) {
        self.baseURL = baseURL
        super.init()
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    }

    static func huggingFace(_ m: Manifest.Model, _ f: Manifest.File) -> URL {
        URL(string: "https://huggingface.co/\(m.repo)/resolve/\(m.revision)/\(f.path)")!
    }

    static func free(at url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    func fetch(_ model: Manifest.Model, into root: URL) async throws {
        let dir = root.appendingPathComponent(model.id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let missing = model.files.filter { !Self.isComplete($0, in: dir) }
        let needed = missing.reduce(Int64(0)) { $0 + $1.size }
        let free = Self.free(at: dir)
        if needed > free - (2 << 30) { throw ModelSetupError.insufficientDisk(needed: needed, free: free) }
        for file in missing { try await fetch(file, of: model, into: dir) }
    }

    static func isComplete(_ file: Manifest.File, in dir: URL) -> Bool {
        let url = dir.appendingPathComponent(file.path)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64,
              size == file.size else { return false }
        return true  // completeness is established by the verified rename below
    }

    private func fetch(_ file: Manifest.File, of model: Manifest.Model, into dir: URL) async throws {
        let final = dir.appendingPathComponent(file.path)
        let part = final.appendingPathExtension("part")
        try FileManager.default.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let have = (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        if have < file.size {
            var request = URLRequest(url: baseURL(model, file))
            if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
            handle = try FileHandle(forWritingTo: part)
            try handle?.seekToEnd()
            defer { try? handle?.close(); handle = nil }
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                continuation = c
                session.dataTask(with: request).resume()
            }
        }
        guard (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) == file.size else {
            try? FileManager.default.removeItem(at: part)
            throw ModelSetupError.sizeMismatch(file.path)
        }
        guard try Self.sha256(of: part) == file.sha256 else {
            try? FileManager.default.removeItem(at: part)
            throw ModelSetupError.checksumMismatch(file.path)
        }
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: part, to: final)
    }

    static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200, let h = handle { try? h.truncate(atOffset: 0) }   // server ignored Range: restart
        completionHandler(status == 200 || status == 206 ? .allow : .cancel)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        try? handle?.write(contentsOf: data)
        onBytes?(Int64(data.count))
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let c = continuation
        continuation = nil
        if error != nil, status != 200 && status != 206 && status != 0 { c?.resume(throwing: ModelSetupError.badStatus(status)); return }
        if let error { c?.resume(throwing: error); return }
        c?.resume()
    }
}
