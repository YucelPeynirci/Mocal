import SwiftUI
import AppKit

@main
struct SimpleMacAIApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup("SimpleMacAI") {
            ContentView().environmentObject(store).frame(minWidth: 640, minHeight: 440)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Project…") { store.openFolder() }.keyboardShortcut("o")
            }
        }
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var tabs: [ProjectTab] = []
    @Published var selection: UUID?
    let settings = AgentSettings.resolve()
    private let defaultsKey = "projects"

    init() {
        for path in UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [] {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { add(URL(fileURLWithPath: path), save: false) }
        }
        selection = tabs.first?.id
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Open Project"
        if panel.runModal() == .OK, let url = panel.url { add(url, save: true) }
    }

    func add(_ url: URL, save: Bool) {
        if let existing = tabs.first(where: { $0.folder == url }) { selection = existing.id; return }
        let tab = ProjectTab(folder: url, settings: settings)
        tabs.append(tab)
        selection = tab.id
        if save { persist() }
    }

    func close(_ tab: ProjectTab) {
        tab.close()
        tabs.removeAll { $0.id == tab.id }
        if selection == tab.id { selection = tabs.last?.id }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(tabs.map(\.folder.path), forKey: defaultsKey)
    }
}
