import Foundation

/// One-time move from the pre-release name, so an existing model download, chats
/// and recent folders survive the rename. This file is the only place the old
/// name appears. Nothing is copied or deleted: the data directory is renamed.
enum LegacyMigration {
    static let oldDirectory = "SimpleMacAI"
    static let oldDefaultsDomain = "org.simplemacai.app"
    static let defaultsKeys = ["openFolders", "recentFolders"]

    /// Renames `<base>/SimpleMacAI` to `<base>/Mocal` when only the old one exists,
    /// is a real directory (not a symlink) and belongs to this user.
    @discardableResult
    static func moveSupport(base: URL, newName: String = "Mocal") -> Bool {
        let fm = FileManager.default
        let old = base.appendingPathComponent(oldDirectory, isDirectory: true)
        let new = base.appendingPathComponent(newName, isDirectory: true)
        guard !fm.fileExists(atPath: new.path),
              let attrs = try? fm.attributesOfItem(atPath: old.path),
              attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return false }
        return (try? fm.moveItem(at: old, to: new)) != nil
    }

    /// Copies recent and open folders from the old preferences domain, only into empty keys.
    static func copyDefaults(from old: [String: Any]?, to defaults: UserDefaults) {
        guard let old else { return }
        for key in defaultsKeys where defaults.object(forKey: key) == nil {
            if let value = old[key] as? [String] { defaults.set(value, forKey: key) }
        }
    }

    static func run() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        moveSupport(base: base)
        copyDefaults(from: UserDefaults.standard.persistentDomain(forName: oldDefaultsDomain), to: .standard)
    }
}
