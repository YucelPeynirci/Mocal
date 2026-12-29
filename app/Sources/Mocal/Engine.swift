import Foundation

/// The one shared inference engine (microMLX), loopback only. Started on
/// demand, never restarted behind the user's back, stopped when the app quits.
@MainActor
final class Engine: ObservableObject {
    enum State: Equatable { case stopped, starting, ready, failed(String) }
    @Published private(set) var state: State = .stopped
    @Published private(set) var appliedSsdMaxGiB: Int?
    var onUnexpectedExit: (() -> Void)?
    private var process: Process?
    private var telemetry: URL?
    private var telemetryStart: UInt64 = 0
    private var telemetryEnd: UInt64 = 0
    private var lastPerformance: InferencePerformance?
    private(set) var bestPrefillTps: Double?
    private(set) var port: Int
    private var listener: FileHandle?

    nonisolated static let defaultSsdCacheLimitGiB = 20
    nonisolated static let ssdCacheLimitOptionsGiB = [5, 10, 20, 40, 80, 0]

    init(port: Int = 0) { self.port = port }

    var endpoint: String { "http://127.0.0.1:\(port)/v1" }

    /// Keep the same kernel-owned endpoint across model changes and ACP retries.
    /// No discovery request or prompt can go to a process that bound the port first.
    func reserveEndpoint() throws -> FileHandle {
        if let listener { return listener }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ENFILE) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        guard let requested = UInt16(exactly: port) else { throw POSIXError(.EINVAL) }
        address.sin_port = requested.bigEndian
        var length = socklen_t(address.sin_len)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                      bind(fd, addr, length) == 0, listen(fd, SOMAXCONN) == 0,
                      getsockname(fd, addr, &length) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        port = Int(UInt16(bigEndian: address.sin_port))
        listener = handle
        return handle
    }

    func start(executable: URL, modelDir: URL, cacheDir: URL, ssdMaxGiB: Int = Engine.defaultSsdCacheLimitGiB) async {
        guard process == nil else { return }
        switch state {
        case .stopped, .failed: break
        case .starting, .ready: return
        }
        let clampedLimit = max(0, ssdMaxGiB)
        state = .starting
        appliedSsdMaxGiB = clampedLimit
        Self.stopStale(executable)
        do {
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let log = cacheDir.appendingPathComponent("telemetry.jsonl")
            telemetry = log
            telemetryStart = (try? log.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
            telemetryEnd = telemetryStart
            lastPerformance = nil
            bestPrefillTps = nil
            let p = Process()
            p.standardInput = try reserveEndpoint()
            p.environment = ProcessInfo.processInfo.environment.merging(["MOCAL_INHERIT_LISTENER": "1"]) { _, new in new }
            p.executableURL = executable
            let args = ["--model-dir", modelDir.path, "--host", "127.0.0.1", "--port", "\(port)",
                        "--ssd-cache-dir", cacheDir.path,
                        "--ssd-max-gb", "\(clampedLimit)",
                        "--vision", "lazy"]
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { [weak self] proc in
                Task { @MainActor in
                    guard let self, self.process === proc else { return }
                    self.process = nil
                    guard self.state != .stopped else { return }
                    let wasReady = self.state == .ready
                    self.state = .failed("engine exited (\(proc.terminationStatus))")
                    if wasReady { self.onUnexpectedExit?() }
                }
            }
            try p.run()
            process = p
            // The reserved listener can accept a connection while the model is
            // loading. Bound elapsed time even when every health request times out.
            // The first start of a model also rewrites its files for in-place GPU reads.
            let deadline = ContinuousClock.now + .seconds(1800)
            while ContinuousClock.now < deadline {
                let responding = await healthy()
                guard process === p else { return }
                guard p.isRunning else {
                    process = nil
                    state = .failed("engine exited (\(p.terminationStatus))")
                    return
                }
                if responding { state = .ready; return }
                try await Task.sleep(for: .milliseconds(150))
            }
            process = nil
            p.terminate()
            state = .failed("engine did not become ready")
        } catch {
            state = .failed("\(error)")
        }
    }

    /// An engine left behind by a killed app still holds the model and the port.
    /// Only a process running this exact bundled binary is signalled.
    private static func stopStale(_ executable: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-U", "\(getuid())", "-f", "^" + NSRegularExpression.escapedPattern(for: executable.path) + " "]
        try? p.run()
        p.waitUntilExit()
    }

    func stop() {
        state = .stopped
        process?.terminate()
        process = nil
        bestPrefillTps = nil
        appliedSsdMaxGiB = nil
    }

    func stopForModelChange() async -> Bool {
        bestPrefillTps = nil
        appliedSsdMaxGiB = nil
        guard let old = process else { state = .stopped; return true }
        state = .stopped
        if old.isRunning { old.terminate() }
        for _ in 0..<50 where old.isRunning {
            // Wait for the port and the old model's memory before starting another engine.
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Force-kill if the process didn't respond to SIGTERM within 5 seconds.
        if old.isRunning {
            old.interrupt()  // SIGINT as second chance
            for _ in 0..<10 where old.isRunning {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        if old.isRunning {
            // Last resort: SIGKILL via kill(), guarded against invalid pid.
            let pid = old.processIdentifier
            if pid > 0 { kill(pid, SIGKILL) }
            for _ in 0..<10 where old.isRunning {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        guard !old.isRunning else { return false }
        if process === old { process = nil }
        return true
    }

    func latestPerformance() -> InferencePerformance? {
        guard state == .ready, let telemetry, let file = try? FileHandle(forReadingFrom: telemetry) else { return nil }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd(), end > telemetryStart else { return nil }
        if end == telemetryEnd { return lastPerformance }
        let start = max(telemetryStart, end > 65_536 ? end - 65_536 : 0)
        let readStart = start > telemetryStart ? start - 1 : start
        do {
            try file.seek(toOffset: readStart)
            guard let bytes = try file.read(upToCount: Int(end - readStart)) else { return nil }
            let lines = bytes.split(separator: 10, omittingEmptySubsequences: false)
            // Ignore partial records at either end of the bounded read. Reading 1 byte before `start`
            // keeps a complete record that begins right on a newline boundary while still dropping
            // genuinely partial mid-line fragments.
            if bytes.last == 10 { telemetryEnd = end }
            let complete = lines.dropFirst(readStart > telemetryStart ? 1 : 0).dropLast()
            for line in complete {
                if let record = try? JSONDecoder().decode(InferencePerformance.Record.self, from: Data(line)),
                   !record.cancelled {
                    let perf = InferencePerformance(record)
                    lastPerformance = perf
                    if record.recomputed_tokens >= 1024, record.prefill_ms >= 200,
                       let rate = perf.prefill, rate <= 20_000 {
                        bestPrefillTps = max(bestPrefillTps ?? 0, rate)
                    }
                }
            }
        } catch { return nil }
        return lastPerformance
    }

    /// Best normal prefill speed seen in the current engine session (tokens/s),
    /// used to seed new Auto-context agent processes against false load triggers.
    func prefillBaselineTps() -> Double? {
        _ = latestPerformance()
        return bestPrefillTps
    }

    /// The engine's real context limit, asked once after startup (no polling).
    /// `nil` when it does not report one.
    func contextWindow() async -> UInt64? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let n = (json["max_context_tokens"] as? NSNumber)?.uint64Value, n > 0 else { return nil }
        return n
    }

    func healthy() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}

struct InferencePerformance: Equatable {
    struct Record: Decodable {
        let recomputed_tokens: Int
        let prefill_ms: Double
        let decode_tok_s: Double
        let completion_tokens: Int
        let cancelled: Bool
    }

    let prefill: Double?
    let decode: Double?

    init(_ record: Record) {
        let uncached = Double(record.recomputed_tokens)
        let rate = uncached * 1_000 / record.prefill_ms
        prefill = uncached > 0 && record.prefill_ms > 0 && rate.isFinite ? rate : nil
        decode = record.completion_tokens > 1 && record.decode_tok_s > 0 ? record.decode_tok_s : nil
    }
}

enum DiskUsage {
    /// Total allocated size (falling back to logical size) of regular files under `url`.
    static func directoryBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    /// Removes persisted KV cache entries (`chunks`, `boundaries`) while keeping `telemetry.jsonl` intact.
    static func clearKVCache(at cacheDir: URL) throws {
        let fm = FileManager.default
        for name in ["chunks", "boundaries"] {
            let sub = cacheDir.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: sub.path) {
                try fm.removeItem(at: sub)
            }
        }
    }
}
