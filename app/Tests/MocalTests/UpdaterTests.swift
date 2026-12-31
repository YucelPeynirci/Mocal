import XCTest
@testable import Mocal

final class UpdaterTests: XCTestCase {
    func testSemVerParsingAndComparison() {
        XCTAssertEqual(SemVer("v0.0.2"), SemVer("0.0.2"))
        XCTAssertTrue(SemVer("v0.0.2")! > SemVer("0.0.1")!)
        XCTAssertTrue(SemVer("0.1.0")! > SemVer("0.0.99")!)
        XCTAssertTrue(SemVer("1.0.0")! > SemVer("0.9.9")!)
        XCTAssertNil(SemVer("not-a-version"))
        XCTAssertNil(SemVer("1.2"))
    }

    func testLatestUpdateSelectsHighestValidNonDraftRelease() throws {
        let json = """
        [
          {
            "tag_name": "v0.0.4",
            "draft": true,
            "assets": [
              {"name": "Mocal.zip", "browser_download_url": "https://example.com/v0.0.4/Mocal.zip"}
            ]
          },
          {
            "tag_name": "v0.0.3",
            "draft": false,
            "prerelease": true,
            "html_url": "https://github.com/YucelPeynirci/Mocal/releases/tag/v0.0.3",
            "assets": [
              {"name": "Mocal.zip.sig", "browser_download_url": "https://example.com/Mocal.zip.sig"},
              {"name": "install.sh", "browser_download_url": "https://github.com/YucelPeynirci/Mocal/releases/download/v0.0.3/install.sh"},
              {"name": "Mocal.zip", "browser_download_url": "https://github.com/YucelPeynirci/Mocal/releases/download/v0.0.3/Mocal.zip", "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
            ]
          },
          {
            "tag_name": "v0.0.2",
            "draft": false,
            "prerelease": true,
            "assets": [
              {"name": "Mocal.zip", "browser_download_url": "https://github.com/YucelPeynirci/Mocal/releases/download/v0.0.2/Mocal.zip"}
            ]
          }
        ]
        """.data(using: .utf8)!

        let update = try UpdaterLogic.latestUpdate(from: json, current: SemVer("0.0.2")!)
        XCTAssertEqual(update?.version, SemVer("0.0.3"))
        XCTAssertEqual(update?.expectedSHA256, String(repeating: "a", count: 64))
        XCTAssertEqual(update?.signatureURL?.lastPathComponent, "Mocal.zip.sig")
        XCTAssertEqual(update?.installerURL?.lastPathComponent, "install.sh")

        let none = try UpdaterLogic.latestUpdate(from: json, current: SemVer("0.0.3")!)
        XCTAssertNil(none)
    }

    func testParseInstallerSHA256AndFileDigest() throws {
        let script = """
        #!/bin/sh
        DEFAULT_URL="https://example.com/Mocal.zip"
        DEFAULT_SHA256="c610bc84b19bf8ae6ecae88ee481b318f46f63279333a47a0fdea7495a60b654"
        """
        XCTAssertEqual(
            UpdaterLogic.parseInstallerSHA256(script),
            "c610bc84b19bf8ae6ecae88ee481b318f46f63279333a47a0fdea7495a60b654"
        )

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("updater-sha-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("hello mocal".utf8).write(to: tmp)
        let digest = try UpdaterLogic.sha256Hex(of: tmp)
        XCTAssertEqual(digest.count, 64)
        XCTAssertEqual(digest, "092a51988df04d01e0c215cb006ce5628d36e10fed5f74c4871992e25447774c")
    }

    func testOnlyOldUpdateFoldersAreRemoved() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let stage = AppUpdater.stagePrefix + UUID().uuidString
        for name in [stage, AppUpdater.stagePrefix + "notes", "Mocal.app"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let link = AppUpdater.stagePrefix + UUID().uuidString
        try fm.createSymbolicLink(at: root.appendingPathComponent(link), withDestinationURL: root.appendingPathComponent("Mocal.app"))
        AppUpdater.removeOldStages(in: root)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).count, 4, "a running update keeps its folder")
        AppUpdater.removeOldStages(in: root, now: Date().addingTimeInterval(90_000))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: root.path)), [link, AppUpdater.stagePrefix + "notes", "Mocal.app"])
    }

    func testRunToolDrainsLargeStderrWithoutDeadlock() throws {
        // Writing >64 KiB to stderr would deadlock if the parent waited before reading the pipe.
        try AppUpdater.runTool("/bin/sh", ["-c", "head -c 131072 /dev/zero | tr '\\0' 'x' >&2"])
        XCTAssertThrowsError(
            try AppUpdater.runTool("/bin/sh", ["-c", "head -c 131072 /dev/zero | tr '\\0' 'e' >&2; exit 7"])
        ) { err in
            XCTAssertTrue(err.localizedDescription.hasPrefix("eeee"))
        }
    }
}
