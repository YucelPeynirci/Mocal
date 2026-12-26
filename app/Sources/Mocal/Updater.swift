import AppKit
import CryptoKit
import Foundation

struct SemVer: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
        let core = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? s
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3, parts.allSatisfy({ $0 >= 0 }) else { return nil }
        major = parts[0]; minor = parts[1]; patch = parts[2]
    }

    var string: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

struct AppRelease: Equatable, Sendable {
    let version: SemVer
    let tag: String
    let zipURL: URL
    let expectedSHA256: String?
    let installerURL: URL?
    let pageURL: URL?
}

enum UpdaterLogic {
    static let releasesAPI = URL(string: "https://api.github.com/repos/YucelPeynirci/Mocal/releases?per_page=10")!

    static func currentVersion(bundle: Bundle = .main) -> SemVer {
        if let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let v = SemVer(raw) {
            return v
        }
        return SemVer("0.0.2")!
    }

    /// Picks the highest non-draft release newer than `current` that ships `Mocal.zip` over HTTPS.
    static func latestUpdate(from releasesData: Data, current: SemVer) throws -> AppRelease? {
        guard let list = try JSONSerialization.jsonObject(with: releasesData) as? [[String: Any]] else {
            return nil
        }
        var best: AppRelease?
        for item in list {
            if (item["draft"] as? Bool) == true { continue }
            guard let tag = item["tag_name"] as? String, let ver = SemVer(tag), ver > current else { continue }
            guard let assets = item["assets"] as? [[String: Any]] else { continue }
            guard let zipAsset = assets.first(where: { ($0["name"] as? String) == "Mocal.zip" }),
                  let urlStr = zipAsset["browser_download_url"] as? String,
                  let zipURL = URL(string: urlStr), zipURL.scheme == "https" else { continue }
            let sha = parseSHA256Digest(zipAsset["digest"] as? String)
            let installerURL: URL? = assets.first(where: { ($0["name"] as? String) == "install.sh" })
                .flatMap { $0["browser_download_url"] as? String }
                .flatMap(URL.init(string:))
                .flatMap { $0.scheme == "https" ? $0 : nil }
            let pageURL = (item["html_url"] as? String).flatMap(URL.init(string:))
            let candidate = AppRelease(version: ver, tag: tag, zipURL: zipURL, expectedSHA256: sha,
                                       installerURL: installerURL, pageURL: pageURL)
            if best == nil || candidate.version > best!.version {
                best = candidate
            }
        }
        return best
    }

    static func parseSHA256Digest(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let hex = raw.hasPrefix("sha256:") ? String(raw.dropFirst(7)) : raw
        let lower = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.count == 64, lower.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return lower
    }

    static func parseInstallerSHA256(_ script: String) -> String? {
        for line in script.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard s.hasPrefix("DEFAULT_SHA256=") else { continue }
            let val = s.dropFirst("DEFAULT_SHA256=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if let hex = parseSHA256Digest(val) { return hex }
        }
        return nil
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
final class AppUpdater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case available(AppRelease)
        case updating(String)
        case failed(AppRelease, String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastCheckMessage: String?
    @Published var dismissed = false
    private var checkTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?

    func checkOnLaunch() {
        guard ProcessInfo.processInfo.environment["MOCAL_SKIP_UPDATE_CHECK"] == nil else { return }
        check(manual: false)
    }

    func checkManually() {
        dismissed = false
        check(manual: true)
    }

    private func check(manual: Bool) {
        guard checkTask == nil, installTask == nil else { return }
        checkTask = Task {
            defer { checkTask = nil }
            state = .checking
            if manual { lastCheckMessage = nil }
            do {
                var req = URLRequest(url: UpdaterLogic.releasesAPI)
                req.timeoutInterval = 10
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    state = .idle
                    if manual { lastCheckMessage = "Could not check for updates right now." }
                    return
                }
                let current = UpdaterLogic.currentVersion()
                if let release = try UpdaterLogic.latestUpdate(from: data, current: current) {
                    dismissed = false
                    lastCheckMessage = "Mocal v\(release.version.string) is available."
                    state = .available(release)
                } else {
                    state = .idle
                    if manual { lastCheckMessage = "Mocal v\(current.string) is up to date." }
                }
            } catch {
                // Network offline or rate-limited on launch: stay silent unless manually requested.
                state = .idle
                if manual { lastCheckMessage = "Could not check for updates right now." }
            }
        }
    }

    func install(_ release: AppRelease, beforeReplace: @escaping @MainActor () -> Void) {
        guard installTask == nil else { return }
        installTask = Task {
            defer { installTask = nil }
            let fm = FileManager.default
            let stage = fm.temporaryDirectory.appendingPathComponent("MocalUpdate-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: stage) }
            do {
                try fm.createDirectory(at: stage, withIntermediateDirectories: true)
                state = .updating("Downloading v\(release.version.string)…")
                let (tmpZip, resp) = try await URLSession.shared.download(from: release.zipURL)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    throw UpdateError("Could not download the update.")
                }
                let zipURL = stage.appendingPathComponent("Mocal.zip")
                try fm.moveItem(at: tmpZip, to: zipURL)

                state = .updating("Verifying v\(release.version.string)…")
                let expected = try await resolveSHA256(for: release)
                let unpacked = stage.appendingPathComponent("unpacked", isDirectory: true)
                let newApp = try await Task.detached(priority: .userInitiated) {
                    let actual = try UpdaterLogic.sha256Hex(of: zipURL)
                    guard actual == expected else {
                        throw UpdateError("Update checksum verification failed.")
                    }
                    try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
                    try Self.runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, unpacked.path])
                    let app = unpacked.appendingPathComponent("Mocal.app", isDirectory: true)
                    guard FileManager.default.fileExists(atPath: app.path) else {
                        throw UpdateError("Update archive is missing Mocal.app.")
                    }
                    try Self.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
                    let infoURL = app.appendingPathComponent("Contents/Info.plist")
                    let plistData = try Data(contentsOf: infoURL)
                    guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                          (plist["CFBundleIdentifier"] as? String) == "org.mocal.app" else {
                        throw UpdateError("Unexpected application bundle identifier.")
                    }
                    return app
                }.value

                let target = installTargetURL()
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let backup = target.deletingLastPathComponent().appendingPathComponent(".Mocal.previous-\(UUID().uuidString)")

                state = .updating("Installing v\(release.version.string)…")
                beforeReplace()
                if fm.fileExists(atPath: target.path) {
                    try fm.moveItem(at: target, to: backup)
                }
                do {
                    try fm.moveItem(at: newApp, to: target)
                } catch {
                    if fm.fileExists(atPath: backup.path), !fm.fileExists(atPath: target.path) {
                        try? fm.moveItem(at: backup, to: target)
                    }
                    throw error
                }
                try? fm.removeItem(at: backup)

                // Relaunch the updated app and exit this process without a quit prompt.
                AppDelegate.skipQuitConfirmation = true
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: target, configuration: config)
                NSApp.terminate(nil)
            } catch {
                state = .failed(release, error.localizedDescription)
            }
        }
    }

    private func resolveSHA256(for release: AppRelease) async throws -> String {
        if let sha = release.expectedSHA256 { return sha }
        if let installerURL = release.installerURL {
            var req = URLRequest(url: installerURL)
            req.timeoutInterval = 15
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let text = String(data: data, encoding: .utf8),
               let sha = UpdaterLogic.parseInstallerSHA256(text) {
                return sha
            }
        }
        throw UpdateError("Release checksum is missing.")
    }

    private func installTargetURL() -> URL {
        let current = Bundle.main.bundleURL
        if current.pathExtension == "app",
           FileManager.default.isWritableFile(atPath: current.deletingLastPathComponent().path) {
            return current
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Mocal.app", isDirectory: true)
    }

    nonisolated static func runTool(_ path: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        try p.run()
        try? err.fileHandleForWriting.close()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(p.terminationStatus)"
            throw UpdateError(msg.isEmpty ? "Command failed (\(p.terminationStatus))" : msg)
        }
    }

    private struct UpdateError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { self.errorDescription = message }
    }
}
