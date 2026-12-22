import AppKit
import SwiftUI

struct MocalSettings: View {
    @EnvironmentObject private var store: Store
    @State private var cacheBytes: Int64?
    @State private var measuringCache = false
    @State private var cacheBusy = false
    @State private var cacheStatus: String?

    var body: some View {
        Form {
            Section("Model") {
                LabeledContent("Selected model", value: store.selectedModel?.name ?? "—")
                ModelSourceControls()
                switch store.setup {
                case .downloading(let count, let total), .verifying(let count, let total):
                    HStack(spacing: 10) {
                        ProgressView(value: Double(count), total: Double(max(total, 1))) {
                            Text(store.downloadNote ?? (store.setup == .verifying(received: count, total: total)
                                 ? "Verifying files…" : "Downloading model…"))
                        }
                        Button("Pause") { store.cancelDownload() }
                            .controlSize(.small)
                    }
                case .starting:
                    ProgressView("Starting model…").controlSize(.small)
                case .unavailable(let message), .downloadFailed(let message):
                    Text(message).foregroundStyle(.secondary)
                default:
                    EmptyView()
                }
            }
            Section("Disk KV Cache") {
                Picker("Cache limit", selection: $store.ssdCacheLimitGiB) {
                    ForEach(Engine.ssdCacheLimitOptionsGiB, id: \.self) { gib in
                        Text(Self.limitLabel(gib)).tag(gib)
                    }
                }
                cacheUsageRow
                if let applied = store.engine.appliedSsdMaxGiB,
                   store.engine.state == .ready,
                   applied != store.ssdCacheLimitGiB {
                    HStack {
                        Text("Restart the model to apply the new cache limit.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart Model") {
                            cacheBusy = true
                            cacheStatus = nil
                            Task {
                                defer { cacheBusy = false }
                                let ok = await store.restartEngine()
                                cacheStatus = ok ? "Cache limit applied." : "Finish running tasks before restarting."
                                await refreshCacheSize()
                            }
                        }
                        .controlSize(.small)
                        .disabled(cacheBusy || store.hasBusyTabs)
                    }
                }
                if let cacheStatus {
                    Text(cacheStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Storage") {
                if let directory = store.modelDirectory { path("Selected model", directory) }
                path("Downloaded models", store.models)
                path("Conversations", store.settings.dataDir)
                path("Inference cache", store.cacheDirectory)
                path("Application data", Store.support)
                if let bundleID = Bundle.main.bundleIdentifier,
                   let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
                    path("Preferences & recents", library.appendingPathComponent("Preferences")
                        .appendingPathComponent(bundleID + ".plist"))
                }
            }
            Section("About") {
                LabeledContent("Version", value: "v\(UpdaterLogic.currentVersion().string)")
                HStack {
                    if case .checking = store.updater.state {
                        ProgressView().controlSize(.small)
                        Text("Checking for updates…").font(.callout).foregroundStyle(.secondary)
                    } else if let msg = store.updater.lastCheckMessage {
                        Text(msg).font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Automatic checks run at launch.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates") { store.updater.checkManually() }
                        .disabled(store.updater.state == .checking)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 540, idealWidth: 580, minHeight: 520, idealHeight: 640)
        .task { await refreshCacheSize() }
        .onChange(of: store.cacheDirectory) { _, _ in Task { await refreshCacheSize() } }
    }

    @ViewBuilder
    private var cacheUsageRow: some View {
        let limitBytes: Int64 = store.ssdCacheLimitGiB > 0 ? Int64(store.ssdCacheLimitGiB) * 1_073_741_824 : 0
        let used = cacheBytes ?? 0
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Disk usage")
                Spacer()
                if measuringCache && cacheBytes == nil {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(Self.usageSummary(usedBytes: used, limitGiB: store.ssdCacheLimitGiB))
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                Button { Task { await refreshCacheSize() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(measuringCache || cacheBusy)
                .help("Refresh disk cache usage")
                Button("Clear Cache") {
                    cacheBusy = true
                    cacheStatus = nil
                    Task {
                        defer { cacheBusy = false }
                        let ok = await store.clearKVCache()
                        cacheStatus = ok ? "Disk KV cache cleared." : "Wait for running tasks to finish before clearing cache."
                        await refreshCacheSize()
                    }
                }
                .controlSize(.small)
                .disabled(cacheBusy || store.hasBusyTabs || (cacheBytes ?? 0) == 0)
            }
            if limitBytes > 0 {
                ProgressView(value: Double(min(used, limitBytes)), total: Double(limitBytes))
                    .tint(Double(used) / Double(limitBytes) >= 0.9 ? .orange : .accentColor)
            }
            Text("Stores reusable prompt prefixes on SSD so long chats stay fast. Older entries are evicted automatically when the limit is reached.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func refreshCacheSize() async {
        measuringCache = true
        let dir = store.cacheDirectory
        let bytes = await Task.detached(priority: .utility) {
            DiskUsage.directoryBytes(at: dir)
        }.value
        cacheBytes = bytes
        measuringCache = false
    }

    static func limitLabel(_ gib: Int) -> String {
        if gib == 0 { return "Unlimited" }
        if gib == Engine.defaultSsdCacheLimitGiB { return "\(gib) GB (Default)" }
        return "\(gib) GB"
    }

    static func usageSummary(usedBytes: Int64, limitGiB: Int) -> String {
        let usedText = ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .binary)
        if limitGiB <= 0 { return "\(usedText) (Unlimited)" }
        return "\(usedText) / \(limitGiB) GiB"
    }

    private func path(_ name: String, _ url: URL) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(url.path(percentEncoded: false))
                    .font(.caption.monospaced())
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(url.path)
                Button {
                    // Reveal the closest existing parent before the first write.
                    let parent = url.existsOrParent
                    if parent == url && url.hasDirectoryPath { NSWorkspace.shared.open(url) }
                    else { NSWorkspace.shared.activateFileViewerSelecting([parent]) }
                } label: {
                    Label("Show \(name) in Finder", systemImage: "folder").labelStyle(.iconOnly)
                }
                .help("Show in Finder")
            }
        } label: {
            Text(name).fixedSize(horizontal: true, vertical: false)
        }
    }
}

struct ModelSourceControls: View {
    @EnvironmentObject private var store: Store
    @State private var input = ""
    @State private var candidate: Manifest.Model?
    @State private var lastError: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let model = store.defaultModel {
                Text("Default model URL").font(.caption).foregroundStyle(.secondary)
                Link(model.source.absoluteString, destination: model.source)
                    .font(.caption).textSelection(.enabled)
            }
            if let model = store.selectedModel, model.experimental == true {
                Link("Open selected model on Hugging Face", destination: model.source)
                    .font(.caption)
            }
            HStack {
                TextField("Hugging Face model URL", text: $input, prompt: Text(verbatim: "https://huggingface.co/owner/model"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: input) { _, _ in candidate = nil; lastError = nil }
                    .onSubmit(check)
                Button("Check Model", action: check).disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .disabled(busy || !store.canSelectModel)
            Text("Try a public MLX Qwen4 MoE model for this launch.")
                .font(.caption).foregroundStyle(.secondary)
            if busy { ProgressView().controlSize(.small) }
            if let candidate {
                let remaining = ModelDownloader.remainingBytes(of: candidate, in: store.models)
                let size = ByteCountFormatter.string(fromByteCount: remaining, countStyle: .file)
                LabeledContent(candidate.name, value: remaining > 0 ? size + " to download" : "Downloaded")
                    .font(.callout)
                Button(remaining > 0 ? "Download and Use" : "Use Model") {
                    select(candidate, download: remaining > 0)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || !store.canSelectModel || store.hasBusyTabs)
            }
            if let model = store.defaultModel, store.selectedModel?.experimental == true {
                Button("Use Default Model") { select(model, download: false) }
                    .disabled(busy || !store.canSelectModel || store.hasBusyTabs)
            }
            if store.hasBusyTabs {
                Text("Finish running chats before switching models.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let lastError {
                Label(lastError, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private func check() {
        guard !busy, store.canSelectModel, !input.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy = true
        candidate = nil
        lastError = nil
        let url = input
        Task {
            defer { busy = false }
            do {
                if let model = store.defaultModel, try ModelSource.repository(url) == model.repo {
                    candidate = model
                } else {
                    candidate = try await ModelSource.resolve(url)
                }
            } catch {
                lastError = (error as? ModelSource.SourceError)?.localizedDescription
                    ?? ModelSource.SourceError.unavailable.localizedDescription
            }
        }
    }

    private func select(_ model: Manifest.Model, download: Bool) {
        busy = true
        lastError = nil
        Task {
            defer { busy = false }
            if await store.selectModel(model, download: download) { candidate = nil }
            else { lastError = "Wait for the current model operation and all chats to finish, then try again." }
        }
    }
}
