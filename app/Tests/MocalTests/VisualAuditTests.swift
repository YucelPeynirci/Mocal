import AppKit
import SwiftUI
import XCTest
@testable import Mocal

@MainActor
final class VisualAuditTests: XCTestCase {
    private func render<V: View>(_ view: V, size: NSSize, dark: Bool, to url: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        let root = view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .preferredColorScheme(dark ? .dark : .light)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = appearance
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()

        // Allow SwiftUI to settle one runloop turn.
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()

        let bounds = host.bounds
        guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else {
            XCTFail("Failed to allocate bitmapImageRep")
            return
        }
        host.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG")
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
        window.close()
    }

    func testCaptureVisualExperienceScreens() throws {
        guard let outPath = ProcessInfo.processInfo.environment["MOCAL_VISUAL_OUT"], !outPath.isEmpty else {
            throw XCTSkip("MOCAL_VISUAL_OUT not set")
        }
        let outDir = URL(fileURLWithPath: outPath, isDirectory: true)

        let defaultModel = Manifest.Model(
            repo: "Mocal/Qwen4-35B-A3B-oQ3e-mtp",
            revision: "1234567890abcdef1234567890abcdef12345678",
            license: "Apache-2.0",
            min_working_set_gib: 6.0,
            files: [.init(path: "model.safetensors", size: 28_700_000_000, sha256: "a")],
            experimental: nil
        )
        let optionalModel = Manifest.Model(
            repo: "lmstudio-community/Qwen4-35B-A3B-MLX-4bit",
            revision: "abcdef1234567890abcdef1234567890abcdef12",
            license: "Apache-2.0",
            min_working_set_gib: 7.0,
            files: [.init(path: "model.safetensors", size: 21_400_000_000, sha256: "b")],
            experimental: true
        )
        let candidateModel = Manifest.Model(
            repo: "mlx-community/Qwen4-35B-A3B-MLX-8bit",
            revision: "fedcba0987654321fedcba0987654321fedcba09",
            license: "Apache-2.0",
            min_working_set_gib: 9.0,
            files: [.init(path: "model.safetensors", size: 36_800_000_000, sha256: "c")],
            experimental: true
        )

        // 1. Welcome screen (Light & Dark)
        let welcomeStore = Store(inertForTesting: true)
        welcomeStore.seedVisualState(
            defaultModel: defaultModel,
            selectedModel: defaultModel,
            installedOptionalModels: [optionalModel],
            recents: [
                "/Users/demo/Projects/SimpleMacAI",
                "/Users/demo/Documents/ResearchNotes",
                "/Users/demo/Projects/Website"
            ]
        )
        let welcomeView = VStack(spacing: 0) {
            Welcome().environmentObject(welcomeStore)
            Divider()
            StatusBar(tab: nil, engine: welcomeStore.engine,
                      activeModelName: defaultModel.name,
                      switchingModelName: nil)
        }
        try render(welcomeView, size: NSSize(width: 920, height: 640), dark: false,
                   to: outDir.appendingPathComponent("welcome-light.png"))
        try render(welcomeView, size: NSSize(width: 920, height: 640), dark: true,
                   to: outDir.appendingPathComponent("welcome-dark.png"))

        // 2. Settings — Models tab (Light & Dark) with search results, candidate card, and background download
        let settingsStore = Store(inertForTesting: true)
        settingsStore.seedVisualState(
            defaultModel: defaultModel,
            selectedModel: defaultModel,
            installedOptionalModels: [optionalModel],
            optionalDownload: .downloading(model: candidateModel, received: 14_200_000_000, total: candidateModel.totalBytes),
            optionalDownloadRate: 48_000_000
        )
        let sampleResults: [ModelSource.SearchResult] = [
            .init(repo: "lmstudio-community/Qwen4-35B-A3B-MLX-4bit", downloads: 18420, likes: 112, tags: ["mlx"]),
            .init(repo: "mlx-community/Qwen4-35B-A3B-MLX-8bit", downloads: 9310, likes: 64, tags: ["mlx"]),
            .init(repo: "mlx-community/Qwen4-35B-A3B-MLX-3bit", downloads: 5120, likes: 41, tags: ["mlx"]),
        ]
        let modelsTab = ModelsSettingsTab(query: "qwen4", results: sampleResults, candidate: candidateModel)
            .environmentObject(settingsStore)
        try render(modelsTab, size: NSSize(width: 640, height: 760), dark: false,
                   to: outDir.appendingPathComponent("settings-models-light.png"))
        try render(modelsTab, size: NSSize(width: 640, height: 760), dark: true,
                   to: outDir.appendingPathComponent("settings-models-dark.png"))

        // 3. Full TabView Settings window
        let fullSettings = MocalSettings().environmentObject(settingsStore)
        try render(fullSettings, size: NSSize(width: 640, height: 660), dark: false,
                   to: outDir.appendingPathComponent("settings-window-light.png"))

        // 4. Chat view with Composer model selector & StatusBar (Light & Dark, plus switching indicator)
        let chatStore = Store(inertForTesting: true)
        chatStore.seedVisualState(
            defaultModel: defaultModel,
            selectedModel: optionalModel,
            installedOptionalModels: [optionalModel],
            switchingToModelName: "Qwen4-35B-A3B-MLX-4bit"
        )
        let tab = ProjectTab(folder: URL(fileURLWithPath: "/Users/demo/Projects/SimpleMacAI"),
                             settings: { AgentSettings.resolve() })
        tab.ready = true
        tab.selectedModelID = optionalModel.directoryName
        tab.items = [
            .init(kind: .user, text: "Check Engine.swift for any shutdown edge cases."),
            .init(kind: .assistant, text: "I inspected `Engine.swift`. `stopForModelChange()` now escalates from `SIGTERM` to `SIGINT` and `SIGKILL` with a `pid > 0` guard.")
        ]
        tab.invalidate()
        let chatScreen = VStack(spacing: 0) {
            ChatView(tab: tab).environmentObject(chatStore)
            Divider()
            StatusBar(tab: tab, engine: chatStore.engine,
                      activeModelName: optionalModel.name,
                      switchingModelName: chatStore.switchingToModelName)
        }
        try render(chatScreen, size: NSSize(width: 920, height: 640), dark: false,
                   to: outDir.appendingPathComponent("chat-light.png"))
        try render(chatScreen, size: NSSize(width: 920, height: 640), dark: true,
                   to: outDir.appendingPathComponent("chat-dark.png"))

        // 5. A very long permission request in the smallest window: the buttons must stay visible.
        tab.permission = .init(rpcID: 1, title: "bash: " + (1...60).map { "echo step \($0) && ls -la build/output" }.joined(separator: "\n"), options: [
            .init(id: "once", name: "Allow once", kind: "allow_once"),
            .init(id: "always", name: "Always allow in this chat", kind: "allow_always"),
            .init(id: "no", name: "Reject", kind: "reject_once"),
        ])
        try render(chatScreen, size: NSSize(width: 640, height: 440), dark: false,
                   to: outDir.appendingPathComponent("permission-long.png"))

        // 6. A new file: its text is shown before the user allows it.
        tab.handle(.toolStarted(id: "w", title: "write notes.txt", change: .init(["path": "notes.txt", "content": "First line\nSecond line\nThird line"])))
        tab.permission = .init(rpcID: 1, title: "write: notes.txt", options: [
            .init(id: "once", name: "Allow once", kind: "allow_once"),
            .init(id: "always", name: "Allow new files in this project this session", kind: "allow_always"),
            .init(id: "no", name: "Reject", kind: "reject_once"),
        ])
        XCTAssertEqual(tab.change(for: tab.permission!)?.text, "First line\nSecond line\nThird line")
        try render(chatScreen, size: NSSize(width: 640, height: 440), dark: false,
                   to: outDir.appendingPathComponent("permission-write.png"))
        tab.handle(.toolUpdated(id: "w", status: "completed", output: "ok"))
        XCTAssertNil(tab.change(for: tab.permission!))
    }
}
