import Foundation
import CryptoKit

/// A checkpoint pinned to a revision with verified file sizes and digests.
struct Manifest: Codable {
    struct File: Codable, Equatable, Hashable {
        let path: String
        let size: Int64
        let sha256: String
        var gitBlobOID: String? = nil
    }
    struct Model: Codable, Equatable, Hashable, Identifiable {
        let repo: String, revision: String
        let license: String?
        let min_working_set_gib: Double
        let files: [File]
        var experimental: Bool? = nil
        var id: String { directoryName }
        var isDefault: Bool { experimental != true }
        var name: String { String(repo.split(separator: "/").last ?? "model") }
        var source: URL { URL(string: "https://huggingface.co/\(repo)")! }
        var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
        /// Directory name; changes with the pinned revision so versions never mix.
        var directoryName: String {
            if experimental == true { return "experiment-\(repo.replacingOccurrences(of: "/", with: "@"))@\(revision)" }
            return "\(name)-\(revision.prefix(8))"
        }
        var minWorkingSetBytes: UInt64 { UInt64(min_working_set_gib * 1_073_741_824) }
    }
    let version: Int
    let model: Model

    static func bundled() throws -> Manifest {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/manifest.json")
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
    }
}

/// Memory fit estimate for an MLX qwen4_moe checkpoint on this Mac.
enum ModelFit: Equatable {
    case fitsWell
    case fitsWithOffload
    case tooLarge

    var label: String {
        switch self {
        case .fitsWell: return "Fits well"
        case .fitsWithOffload: return "Fits with offload"
        case .tooLarge: return "Too large for this Mac"
        }
    }

    /// Estimates minimum resident working set for an MLX qwen4_moe model (32/256 experts).
    static func estimatedMinWorkingSetGiB(totalBytes: Int64) -> Double {
        guard totalBytes > 0 else { return 6 }
        let totalGiB = Double(totalBytes) / 1_073_741_824
        return min(totalGiB, max(4, (totalGiB * 0.25).rounded()))
    }

    static func assess(model: Manifest.Model, physicalBytes: UInt64, reserveBytes: UInt64 = 1 << 30) -> ModelFit {
        let total = UInt64(max(0, model.totalBytes))
        if total > 0, total <= (physicalBytes * 3) / 4 { return .fitsWell }
        let minNeed = model.minWorkingSetBytes + reserveBytes
        if minNeed <= physicalBytes { return .fitsWithOffload }
        return .tooLarge
    }
}

/// Persists metadata for user-downloaded optional models alongside their verified files.
enum ModelLibrary {
    static let filename = "library.json"

    static func load(in modelsRoot: URL) -> [Manifest.Model] {
        let url = modelsRoot.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url),
              let models = try? JSONDecoder().decode([Manifest.Model].self, from: data) else { return [] }
        // The name becomes a folder that "Delete" removes, so it must stay a single path component.
        return models.filter {
            $0.experimental == true && !$0.directoryName.contains("/") && ModelDownloader.isInstalled($0, in: modelsRoot)
        }
    }

    static func save(_ models: [Manifest.Model], in modelsRoot: URL) throws {
        try FileManager.default.createDirectory(at: modelsRoot, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var seen = Set<String>()
        let unique = models.filter { $0.experimental == true && seen.insert($0.directoryName).inserted }
        let data = try JSONEncoder().encode(unique)
        try data.write(to: modelsRoot.appendingPathComponent(filename), options: .atomic)
    }

    static func add(_ model: Manifest.Model, in modelsRoot: URL) -> [Manifest.Model] {
        var list = load(in: modelsRoot).filter { $0.directoryName != model.directoryName }
        if model.experimental == true && ModelDownloader.isInstalled(model, in: modelsRoot) {
            list.append(model)
        }
        try? save(list, in: modelsRoot)
        return list
    }

    static func remove(_ model: Manifest.Model, in modelsRoot: URL, supportRoot: URL) throws -> [Manifest.Model] {
        let dir = ModelDownloader.directory(of: model, in: modelsRoot)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        let cache = supportRoot.appendingPathComponent("experimental-cache", isDirectory: true)
            .appendingPathComponent(model.directoryName, isDirectory: true)
        if FileManager.default.fileExists(atPath: cache.path) {
            try? FileManager.default.removeItem(at: cache)
        }
        let updated = load(in: modelsRoot).filter { $0.directoryName != model.directoryName }
        try? save(updated, in: modelsRoot)
        return updated
    }
}

/// Downloading is allowed on any Apple Silicon Mac with enough disk; whether
/// inference is safe is a separate, live question. Neither result is a
/// compatibility claim: only measured runs are.
enum Readiness {
    /// Free disk the download needs: remaining bytes plus a margin.
    static func diskShortfall(remaining: Int64, free: Int64, margin: Int64 = 2 << 30) -> Int64 {
        max(0, remaining + margin - free)
    }

    enum Inference: Equatable {
        case ok
        case criticalPressure
        case notNow(needed: UInt64, available: UInt64)   // retry after freeing memory
        case never(needed: UInt64, physical: UInt64)     // working set cannot fit this Mac at all
    }

    /// The model is never changed; this only decides whether starting is safe now.
    static func inference(model: Manifest.Model, availableBytes: UInt64, physicalBytes: UInt64,
                          reserveBytes: UInt64 = 1 << 30, pressure: Headroom.Pressure = .normal) -> Inference {
        let need = model.minWorkingSetBytes + reserveBytes
        if physicalBytes < need { return .never(needed: need, physical: physicalBytes) }
        if pressure == .critical { return .criticalPressure }
        if availableBytes < need { return .notNow(needed: need, available: availableBytes) }
        return .ok
    }
}

enum ModelSetupError: Error, CustomStringConvertible {
    case insufficientDisk(needed: Int64, free: Int64)
    case badStatus(Int)
    case sizeMismatch(String)
    case checksumMismatch(String)
    var description: String {
        switch self {
        case .insufficientDisk(let n, let f):
            let needText = ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
            let freeText = ByteCountFormatter.string(fromByteCount: f, countStyle: .file)
            return "Not enough free disk space: \(needText) more is needed and \(freeText) is free."
        case .badStatus(let c): return "Download failed (HTTP \(c))."
        case .sizeMismatch(let p): return "Size mismatch for \(p)."
        case .checksumMismatch(let p): return "Checksum mismatch for \(p); file discarded."
        }
    }
}

/// Long downloads meet dropped Wi-Fi, sleep and server hiccups. Transient failures
/// resume from the kept partial file on their own; everything else is shown.
enum DownloadRetry {
    static let maxAttempts = 8

    static func isTransient(_ error: Error) -> Bool {
        if let e = error as? ModelSetupError, case .badStatus(let c) = e { return c == 408 || c == 429 || c >= 500 }
        guard let e = error as? URLError else { return false }
        switch e.code {
        case .networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
             .secureConnectionFailed, .resourceUnavailable:
            return true
        default: return false
        }
    }

    /// Exponential backoff, capped at one minute.
    static func delay(attempt: Int) -> Duration { .seconds(min(60, 2 << min(max(attempt, 1) - 1, 5))) }

    static func message(for error: Error) -> String {
        if let e = error as? ModelSetupError { return e.description }
        if let e = error as? URLError, isTransient(e) {
            return "The connection to the download server was lost. Check your internet connection, then choose Resume. Nothing already downloaded is lost."
        }
        return "The download could not finish (\(error.localizedDescription)). Choose Resume to try again."
    }
}

/// Resumable, verified downloader. Files are written as `<name>.part` and renamed
/// only after size and SHA-256 match the manifest, so an interrupted or corrupted
/// download can never be mistaken for a complete model.
final class ModelDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let baseURL: (Manifest.Model, Manifest.File) -> URL
    private var handle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private var status = 0
    private var writeError: Error?
    var onBytes: (@Sendable (Int64) -> Void)?

    init(baseURL: @escaping (Manifest.Model, Manifest.File) -> URL = ModelDownloader.huggingFace) {
        self.baseURL = baseURL
        super.init()
    }

    static func huggingFace(_ m: Manifest.Model, _ f: Manifest.File) -> URL {
        URL(string: "https://huggingface.co/\(m.repo)/resolve/\(m.revision)/\(f.path)")!
    }

    static func free(at url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static func directory(of model: Manifest.Model, in root: URL) -> URL {
        root.appendingPathComponent(model.directoryName, isDirectory: true)
    }

    /// Bytes still to transfer: files not yet verified, minus what `.part` files already hold.
    static func remainingBytes(of model: Manifest.Model, in root: URL) -> Int64 {
        let dir = directory(of: model, in: root)
        return remainingBytes(ofMissing: model.files.filter { !isComplete($0, in: dir) }, in: dir)
    }

    private static func remainingBytes(ofMissing files: [Manifest.File], in dir: URL) -> Int64 {
        files.reduce(Int64(0)) { sum, f in
            let part = dir.appendingPathComponent(f.path).appendingPathExtension("part")
            let have = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
            return sum + f.size - min(have, f.size)
        }
    }

    static func isInstalled(_ model: Manifest.Model, in root: URL) -> Bool {
        let dir = directory(of: model, in: root)
        return model.files.allSatisfy { isComplete($0, in: dir) }
    }

    /// Resumable and cancellable (cancel the calling Task; partial files are kept).
    /// `onVerify` fires before each file's SHA-256 check, which can take a while.
    func fetch(_ model: Manifest.Model, into root: URL, onVerify: (@Sendable () -> Void)? = nil) async throws {
        let dir = Self.directory(of: model, in: root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let missing = model.files.filter { !Self.isComplete($0, in: dir) }
        let needed = Self.remainingBytes(ofMissing: missing, in: dir)
        let free = Self.free(at: dir)
        let shortfall = Readiness.diskShortfall(remaining: needed, free: free)
        if shortfall > 0 { throw ModelSetupError.insufficientDisk(needed: shortfall, free: free) }
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        for file in missing {
            try Task.checkCancellation()
            try await fetch(file, of: model, into: dir, session: session, onVerify: onVerify)
        }
    }

    static func isComplete(_ file: Manifest.File, in dir: URL) -> Bool {
        let url = dir.appendingPathComponent(file.path)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64 else { return false }
        if size == file.size { return true }  // completeness is established by the verified rename below
        // The engine rewrites verified weights once so the GPU can read them in place, which only
        // changes the file header. The data must still end exactly where the header says.
        guard url.pathExtension == "safetensors", abs(size - file.size) <= 64 << 10 else { return false }
        return safetensorsSize(url) == size
    }

    /// File size according to the SafeTensors header.
    private static func safetensorsSize(_ url: URL) -> Int64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 8), prefix.count == 8 else { return nil }
        let length = prefix.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard length <= 64 << 20, let header = try? handle.read(upToCount: Int(length)), header.count == Int(length),
              let entries = try? JSONSerialization.jsonObject(with: header) as? [String: Any] else { return nil }
        let end = entries.values.compactMap { (($0 as? [String: Any])?["data_offsets"] as? [NSNumber])?.last?.int64Value }.max()
        return end.map { 8 + Int64(length) + $0 }
    }

    private func fetch(_ file: Manifest.File, of model: Manifest.Model, into dir: URL, session: URLSession,
                       onVerify: (@Sendable () -> Void)?) async throws {
        let final = dir.appendingPathComponent(file.path)
        let part = final.appendingPathExtension("part")
        try FileManager.default.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        var have = (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        if have > file.size {
            try? FileManager.default.removeItem(at: part)
            FileManager.default.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600])
            onBytes?(-file.size)
            have = 0
        }
        if have < file.size {
            var request = URLRequest(url: baseURL(model, file))
            if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
            handle = try FileHandle(forWritingTo: part)
            defer { try? handle?.close(); handle = nil }
            try handle?.seekToEnd()
            status = 0
            writeError = nil
            let task = session.dataTask(with: request)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    continuation = c
                    task.resume()
                }
            } onCancel: { task.cancel() }
        }
        onVerify?()
        guard (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) == file.size else {
            try? FileManager.default.removeItem(at: part)
            throw ModelSetupError.sizeMismatch(file.path)
        }
        try Task.checkCancellation()
        guard try Self.matches(file, at: part) else {
            try? FileManager.default.removeItem(at: part)
            throw ModelSetupError.checksumMismatch(file.path)
        }
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: part, to: final)
    }

    private static func matches(_ file: Manifest.File, at url: URL) throws -> Bool {
        guard let oid = file.gitBlobOID else { return try sha256(of: url) == file.sha256 }
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(file.size)\0".utf8))
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == oid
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
        if status == 200, let h = handle {
            do {
                let previous = try h.offset()
                if previous > 0 {
                    // The server sent the full file instead of the requested suffix.
                    try h.truncate(atOffset: 0)
                    try h.seek(toOffset: 0)
                    onBytes?(-Int64(previous))
                }
            } catch {
                writeError = error
                completionHandler(.cancel)
                return
            }
        }
        completionHandler(status == 200 || status == 206 ? .allow : .cancel)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard writeError == nil else { return }
        do {
            try handle?.write(contentsOf: data)
            onBytes?(Int64(data.count))
        } catch {
            writeError = error
            dataTask.cancel()
        }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let c = continuation
        continuation = nil
        if let writeError { c?.resume(throwing: writeError); return }
        if error != nil, status != 200 && status != 206 && status != 0 { c?.resume(throwing: ModelSetupError.badStatus(status)); return }
        if let error { c?.resume(throwing: error); return }
        c?.resume()
    }
}
