import XCTest
@testable import Mocal

final class EngineSelectionTests: XCTestCase {
    private func bundle(withAccelerated: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mocal-engine-\(UUID().uuidString)")
        let helpers = root.appendingPathComponent("Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        for name in withAccelerated ? ["oxil-server", "oxil-server-nax"] : ["oxil-server"] {
            let file = helpers.appendingPathComponent(name)
            try Data().write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        return root
    }

    private func os(_ major: Int) -> OperatingSystemVersion { OperatingSystemVersion(majorVersion: major, minorVersion: 0, patchVersion: 0) }

    func testAcceleratedEngineOnlyOnMacOS27AndNewer() throws {
        let root = try bundle(withAccelerated: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(Engine.bundledExecutable(in: root, os: os(27)).lastPathComponent, "oxil-server-nax")
        XCTAssertEqual(Engine.bundledExecutable(in: root, os: os(28)).lastPathComponent, "oxil-server-nax")
        for major in [14, 15, 26] {
            XCTAssertEqual(Engine.bundledExecutable(in: root, os: os(major)).lastPathComponent, "oxil-server")
        }
    }

    func testBaseEngineWhenNoAcceleratedBuildIsBundled() throws {
        let root = try bundle(withAccelerated: false)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(Engine.bundledExecutable(in: root, os: os(27)).lastPathComponent, "oxil-server")
    }
}
