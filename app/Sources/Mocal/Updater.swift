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
    var signatureURL: URL?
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
                                       installerURL: installerURL, pageURL: pageURL,
                                       signatureURL: assets.first { $0["name"] as? String == "Mocal.zip.sig" }
                                        .flatMap { $0["browser_download_url"] as? String }
                                        .flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil })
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

    static func supports(_ minimum: String?, on os: OperatingSystemVersion) -> Bool {
        guard let minimum else { return false }
        let components = minimum.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(components.count),
              components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let required = SemVer((components.map(String.init) + Array(repeating: "0", count: 3 - components.count)).joined(separator: ".")),
              let current = SemVer("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") else { return false }
        return current >= required
    }

    static func authenticated(_ digest: String, signature: Data, key: Data) -> Bool {
        guard let signer = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { return false }
        return signer.isValidSignature(signature, for: Data(digest.utf8))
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
        Self.removeOldStages(in: installTargetURL().deletingLastPathComponent())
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

    func install(_ release: AppRelease, canReplace: @escaping @MainActor () -> Bool,
                 replacing: @escaping @MainActor (Bool) -> Void) {
        guard installTask == nil, canReplace() else { return }
        installTask = Task {
            defer { installTask = nil }
            let fm = FileManager.default
            let target = installTargetURL()
            let stage = target.deletingLastPathComponent().appendingPathComponent(Self.stagePrefix + UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: stage) }
            do {
                guard let keyURL = Bundle.main.url(forResource: "update", withExtension: "pub"),
                      let key = try? Data(contentsOf: keyURL), key.count == 32,
                      let signatureURL = release.signatureURL else {
                    throw UpdateError("No trusted update signature available. See the release instructions.")
                }
                try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                state = .updating("Downloading v\(release.version.string)…")
                let (tmpZip, resp) = try await URLSession.shared.download(from: release.zipURL)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    throw UpdateError("Could not download the update.")
                }
                let zipURL = stage.appendingPathComponent("Mocal.zip")
                try fm.moveItem(at: tmpZip, to: zipURL)

                state = .updating("Verifying v\(release.version.string)…")
                let expected = try await resolveSHA256(for: release)
                let (signature, response) = try await URLSession.shared.data(from: signatureURL)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      UpdaterLogic.authenticated(expected, signature: signature, key: key) else {
                    throw UpdateError("Untrusted update signature.")
                }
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
                    guard plist["CFBundleShortVersionString"] as? String == release.version.string,
                          UpdaterLogic.supports(plist["LSMinimumSystemVersion"] as? String,
                                                on: ProcessInfo.processInfo.operatingSystemVersion) else {
                        throw UpdateError("Incorrect update version or incompatible macOS version.")
                    }
                    return app
                }.value

                state = .updating("Installing v\(release.version.string)…")
                defer { replacing(false) }
                try await Self.replace(newApp, at: target, canReplace: canReplace) {
                    replacing(true)
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    _ = try await NSWorkspace.shared.openApplication(at: target, configuration: config)
                }
                try? fm.removeItem(at: stage)   // terminate exits before the defer above can run
                AppDelegate.skipQuitConfirmation = true
                NSApp.terminate(nil)
            } catch {
                state = .failed(release, error.localizedDescription)
            }
        }
    }

    nonisolated static let stagePrefix = "MocalUpdate-"

    /// Updates installed by v0.0.38 or older left their download folder behind. A day old means no update is using it.
    nonisolated static func removeOldStages(in directory: URL, now: Date = Date()) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? [] {
            guard url.lastPathComponent.hasPrefix(stagePrefix),
                  UUID(uuidString: String(url.lastPathComponent.dropFirst(stagePrefix.count))) != nil,
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, now.timeIntervalSince(modified) > 86_400 else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// Exchange on the destination volume. The old app stays outside the disposable
    /// staging tree until Launch Services accepts the replacement.
    static func replace(_ app: URL, at target: URL, canReplace: () -> Bool,
                        launch: () async throws -> Void) async throws {
        let fm = FileManager.default
        let directory = target.deletingLastPathComponent()
        let lock = directory.appendingPathComponent(".Mocal.install-lock")
        let backup = directory.appendingPathComponent(".Mocal.previous")
        guard canReplace() else { throw UpdateError("Wait for running tasks to finish before updating.") }
        // A lock whose owner is gone was left by an update that was killed.
        if let owner = try? fm.destinationOfSymbolicLink(atPath: lock.path), let pid = pid_t(owner), pid > 0,
           kill(pid, 0) != 0, errno == ESRCH {
            try fm.removeItem(at: lock)
        }
        do {
            try fm.createSymbolicLink(atPath: lock.path, withDestinationPath: String(getpid()))
        } catch CocoaError.fileWriteFileExists {
            throw UpdateError("Another Mocal update is running. Try again when it has finished.")
        }
        defer { try? fm.removeItem(at: lock) }
        guard !fm.fileExists(atPath: backup.path),
              (try? fm.destinationOfSymbolicLink(atPath: backup.path)) == nil,
              (try? fm.destinationOfSymbolicLink(atPath: target.path)) == nil else {
            throw UpdateError("Check the previous installation before updating.")
        }
        let existing = fm.fileExists(atPath: target.path)
        if existing {
            guard Bundle(url: target)?.bundleIdentifier == "org.mocal.app" else {
                throw UpdateError("Unexpected installation at the update destination.")
            }
            try fm.moveItem(at: app, to: backup)
            guard renamex_np(backup.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                try? fm.removeItem(at: backup)
                throw UpdateError("Could not exchange application bundles.")
            }
        } else {
            try fm.moveItem(at: app, to: target)
        }
        do {
            try await launch()
        } catch {
            if existing {
                guard renamex_np(backup.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                    throw UpdateError("Restore the previous app from .Mocal.previous.")
                }
                try fm.removeItem(at: backup)
            } else {
                try fm.moveItem(at: target, to: app)
            }
            throw error
        }
        if existing { try? fm.removeItem(at: backup) }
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
