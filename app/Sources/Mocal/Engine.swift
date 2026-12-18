import Foundation

/// The one shared inference engine (oxil-server), loopback only. Started on
/// demand, never restarted behind the user's back, stopped when the app quits.
@MainActor
final class Engine: ObservableObject {
    enum State: Equatable { case stopped, starting, ready, failed(String) }
    @Published private(set) var state: State = .stopped
    var onUnexpectedExit: (() -> Void)?
    private var process: Process?
    let port: Int

    init(port: Int = 18080) { self.port = port }

    var endpoint: String { "http://127.0.0.1:\(port)/v1" }

    /// macOS 27 and newer run the engine built with MLX's Neural Accelerator kernels (they need that
    /// OS and are faster on M5-class chips); every supported older macOS runs the base engine.
    nonisolated static func bundledExecutable(in bundle: URL = Bundle.main.bundleURL,
                                              os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                                              fileManager: FileManager = .default) -> URL {
        let helpers = bundle.appendingPathComponent("Contents/Helpers")
        let accelerated = helpers.appendingPathComponent("oxil-server-nax")
        if os.majorVersion >= 27, fileManager.isExecutableFile(atPath: accelerated.path) { return accelerated }
        return helpers.appendingPathComponent("oxil-server")
    }

    func start(executable: URL, modelDir: URL, cacheDir: URL) async {
        guard state == .stopped || { if case .failed = state { return true } else { return false } }() else { return }
        state = .starting
        Self.stopStale(executable)
        do {
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let p = Process()
            p.executableURL = executable
            let args = ["--model-dir", modelDir.path, "--host", "127.0.0.1", "--port", "\(port)",
                        "--ssd-cache-dir", cacheDir.path, "--vision", "off"]
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { [weak self] proc in
                Task { @MainActor in
                    guard let self, self.process === proc else { return }
                    self.process = nil
                    let wasReady = self.state == .ready
                    self.state = .failed("engine exited (\(proc.terminationStatus))")
                    if wasReady { self.onUnexpectedExit?() }
                }
            }
            try p.run()
            process = p
            for _ in 0..<600 {                       // model load can take a while
                let responding = await healthy()
                guard process === p else { return }
                guard p.isRunning else {
                    process = nil
                    state = .failed("engine exited (\(p.terminationStatus))")
                    return
                }
                if responding { state = .ready; return }
                try await Task.sleep(for: .milliseconds(500))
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
        p.arguments = ["-U", "\(getuid())", "-f", "^" + NSRegularExpression.escapedPattern(for: executable.deletingLastPathComponent().path) + "/oxil-server(-nax)? "]
        try? p.run()
        p.waitUntilExit()
    }

    func stop() {
        state = .stopped
        process?.terminate()
        process = nil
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
