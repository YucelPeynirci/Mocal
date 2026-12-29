import AppKit
import SwiftUI

struct MocalSettings: View {
    @EnvironmentObject private var store: Store
    @State private var cacheBytes: Int64?
    @State private var measuringCache = false
    @State private var cacheBusy = false
    @State private var cacheStatus: String?

    var body: some View {
        TabView {
            ModelsSettingsTab()
                .environmentObject(store)
                .tabItem { Label("Models", systemImage: "cpu") }

            storageTab
                .tabItem { Label("Cache & Storage", systemImage: "internaldrive") }

            aboutTab
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(minWidth: 580, idealWidth: 640, minHeight: 540, idealHeight: 660)
        .task { await refreshCacheSize() }
        .onChange(of: store.cacheDirectory) { _, _ in Task { await refreshCacheSize() } }
    }

    private var storageTab: some View {
        Form {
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
            Section("Storage Locations") {
                if let directory = store.modelDirectory { path("Active model", directory) }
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
        }
        .formStyle(.grouped)
    }

    private var aboutTab: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Mocal").font(.title3.weight(.semibold))
                        Text("Version v\(UpdaterLogic.currentVersion().string)")
                            .font(.callout).foregroundStyle(.secondary)
                        Text("Local AI for your Mac. · MIT")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("Updates") {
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
        return "\(usedText) / \(limitGiB) GB"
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

struct ModelsSettingsTab: View {
    @EnvironmentObject private var store: Store
    @State private var query: String
    @State private var searching = false
    @State private var inspectingRepo: String?
    @State private var results: [ModelSource.SearchResult]
    @State private var candidate: Manifest.Model?
    @State private var searchError: String?
    @State private var actionStatus: String?
    @State private var switching = false
    @State private var deleting: Manifest.Model?

    init(query: String = "", results: [ModelSource.SearchResult] = [], candidate: Manifest.Model? = nil) {
        _query = State(initialValue: query)
        _results = State(initialValue: results)
        _candidate = State(initialValue: candidate)
    }

    private var physicalBytes: UInt64 { ProcessInfo.processInfo.physicalMemory }

    var body: some View {
        Form {
            Section("Default Model") {
                if let model = store.defaultModel {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(model.name).fontWeight(.semibold)
                            pill("Default", color: .accentColor)
                            if store.selectedModel?.directoryName == model.directoryName {
                                pill("Active", color: .green)
                            }
                            Spacer()
                            Text(sizeString(model.totalBytes))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        HStack {
                            Link(model.repo, destination: model.source).font(.caption)
                            Spacer()
                            if store.selectedModel?.directoryName != model.directoryName,
                               ModelDownloader.isInstalled(model, in: store.models) {
                                Button("Load Now") { loadModel(model) }
                                    .controlSize(.small)
                                    .disabled(switching || !store.canSelectModel || store.hasBusyTabs)
                            }
                        }
                        Text("New chats always start with the default model. You can pick any downloaded model per chat from the composer.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("No bundled model manifest found.").foregroundStyle(.secondary)
                }
            }

            Section("Downloaded Optional Models") {
                if store.installedOptionalModels.isEmpty {
                    Text("No optional models downloaded yet. Search Hugging Face below to add compatible MLX models.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(store.installedOptionalModels) { model in
                        let isActive = store.selectedModel?.directoryName == model.directoryName
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(model.name).fontWeight(.medium)
                                    if isActive { pill("Active", color: .green) }
                                }
                                HStack(spacing: 8) {
                                    Link(model.repo, destination: model.source).font(.caption)
                                    Text("·").foregroundStyle(.tertiary)
                                    Text(sizeString(model.totalBytes))
                                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !isActive {
                                Button("Load") { loadModel(model) }
                                    .controlSize(.small)
                                    .disabled(switching || !store.canSelectModel || store.hasBusyTabs)
                            }
                            Button(role: .destructive) {
                                deleting = model
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .disabled(isActive || store.hasBusyTabs)
                            .help(isActive ? "Active model cannot be deleted" : "Delete downloaded model")
                            .accessibilityLabel("Delete \(model.name)")
                        }
                    }
                }
                if let actionStatus {
                    Text(actionStatus).font(.caption).foregroundStyle(.secondary)
                }
            }

            if store.optionalDownload != .idle {
                Section("Optional Model Download") {
                    optionalDownloadBanner
                }
            }

            Section("Find Compatible Models on Hugging Face") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("Search MLX models or paste Hugging Face URL",
                                  text: $query,
                                  prompt: Text(verbatim: "e.g. qwen4 or https://huggingface.co/owner/model"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(runSearchOrInspect)
                        Button("Search", action: runSearchOrInspect)
                            .disabled(searching || inspectingRepo != nil)
                        Button("Browse MLX") {
                            query = "qwen4"
                            runSearchOrInspect()
                        }
                        .disabled(searching || inspectingRepo != nil)
                    }

                    Text("Public MLX checkpoints (Qwen4 default; experimental support for Qwen2/3, Llama, Mistral, Gemma 2/3, LFM2, Mixtral, Phi-3). Memory fit is estimated from this Mac’s \(physicalBytes >> 30) GiB unified memory.")
                        .font(.caption).foregroundStyle(.secondary)

                    if searching {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Searching Hugging Face…").font(.callout).foregroundStyle(.secondary)
                        }
                    }

                    if let searchError {
                        Label(searchError, systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.orange)
                    }

                    if let candidate {
                        candidateCard(candidate)
                    }

                    if !results.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(results.prefix(12).enumerated()), id: \.element.id) { idx, item in
                                let isDefault = store.defaultModel?.repo.caseInsensitiveCompare(item.repo) == .orderedSame
                                let isInstalled = isDefault || store.installedOptionalModels.contains(where: { $0.repo.caseInsensitiveCompare(item.repo) == .orderedSame })
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(item.name).font(.callout.weight(.medium)).lineLimit(1)
                                            if isDefault { pill("Default", color: .accentColor) }
                                            else if isInstalled { pill("Downloaded", color: .green) }
                                        }
                                        HStack(spacing: 8) {
                                            Text(item.author).font(.caption).foregroundStyle(.secondary)
                                            if item.downloads > 0 {
                                                Text("↓ \(item.downloads.formatted())")
                                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    Spacer()
                                    if inspectingRepo == item.repo {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Button("Check") { inspectRepo(item.repo) }
                                            .controlSize(.small)
                                            .disabled(inspectingRepo != nil)
                                    }
                                }
                                .padding(.vertical, 6)
                                if idx < min(results.count, 12) - 1 { Divider() }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete \(deleting?.name ?? "model")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { model in
            Button("Delete", role: .destructive) {
                actionStatus = store.removeOptionalModel(model) ? "Removed \(model.name)."
                    : "Switch away from this model and finish active chats before deleting it."
            }
        } message: { model in
            Text("This frees \(sizeString(model.totalBytes)). To use the model again, you must download it again.")
        }
    }

    @ViewBuilder
    private var optionalDownloadBanner: some View {
        switch store.optionalDownload {
        case .idle:
            EmptyView()
        case .downloading(let model, let received, let total):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Downloading \(model.name)").fontWeight(.medium)
                    Spacer()
                    Button("Pause") { store.cancelOptionalDownload() }.controlSize(.small)
                }
                ProgressView(value: Double(received), total: Double(max(total, 1))) {
                    HStack {
                        Text("\(sizeString(received)) of \(sizeString(total))").monospacedDigit()
                        Spacer()
                        if let rate = store.optionalDownloadRate, rate >= 1024 {
                            let speed = "\(sizeString(Int64(rate)))/s"
                            let eta = DownloadProgress.etaText(remainingBytes: max(0, total - received), rateBytesPerSec: rate)
                            Text(eta.map { "\(speed) · \($0)" } ?? speed)
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                .tint(.accentColor)
                Text("Downloading in the background. You can keep chatting while it finishes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .verifying(let model, let received, let total):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Verifying \(model.name)…").fontWeight(.medium)
                    Spacer()
                    Button("Pause") { store.cancelOptionalDownload() }.controlSize(.small)
                }
                ProgressView(value: Double(received), total: Double(max(total, 1)))
            }
        case .failed(let model, let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Download failed for \(model.name)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text(message).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Resume Download") { store.downloadOptionalModel(model) }
                        .controlSize(.small)
                    Button("Dismiss") { store.dismissOptionalDownload() }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private func candidateCard(_ model: Manifest.Model) -> some View {
        let remaining = ModelDownloader.remainingBytes(of: model, in: store.models)
        let freeDisk = ModelDownloader.free(at: store.models.existsOrParent)
        let shortfall = Readiness.diskShortfall(remaining: remaining, free: freeDisk)
        let fit = ModelFit.assess(model: model, physicalBytes: physicalBytes)
        let alreadyInstalled = (store.defaultModel?.repo == model.repo && ModelDownloader.isInstalled(model, in: store.models))
            || ModelDownloader.isInstalled(model, in: store.models)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).fontWeight(.semibold)
                    Link(model.repo, destination: model.source).font(.caption)
                }
                Spacer()
                fitBadge(fit)
            }
            HStack(spacing: 14) {
                Text("Size: \(sizeString(model.totalBytes))").font(.caption).monospacedDigit()
                if remaining > 0 && remaining < model.totalBytes {
                    Text("Remaining: \(sizeString(remaining))").font(.caption).monospacedDigit()
                }
                Text("Free disk: \(sizeString(freeDisk))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if shortfall > 0 {
                Label("Free up at least \(sizeString(shortfall)) of disk space to download this model.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                let isDownloadingThis: Bool = {
                    switch store.optionalDownload {
                    case .downloading(let m, _, _), .verifying(let m, _, _):
                        return m.directoryName == model.directoryName
                    default: return false
                    }
                }()
                if alreadyInstalled {
                    Label("Already downloaded", systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.green)
                } else if isDownloadingThis {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Downloading…").font(.callout).foregroundStyle(.secondary)
                    }
                } else if model.isDefault {
                    Button(remaining < model.totalBytes ? "Resume Default Download" : "Download Default Model") {
                        Task { _ = await store.selectModel(model, download: true) }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(shortfall > 0 || !store.canSelectModel)
                } else {
                    Button(remaining < model.totalBytes ? "Resume Download" : "Download Model") {
                        store.downloadOptionalModel(model)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(shortfall > 0 || store.optionalDownload.isActive)
                }
                Spacer()
                Button("Dismiss") { candidate = nil }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }

    private func fitBadge(_ fit: ModelFit) -> some View {
        let color: Color = switch fit {
        case .fitsWell: .green
        case .fitsWithOffload: .blue
        case .tooLarge: .orange
        }
        return pill(fit.label, color: color)
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func runSearchOrInspect() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchError = nil
        if let repo = ModelSource.repositoryOrShorthand(trimmed) {
            inspectRepo(repo)
            return
        }
        searching = true
        candidate = nil
        Task {
            defer { searching = false }
            do {
                let found = try await ModelSource.search(query: trimmed)
                results = found
                if found.isEmpty {
                    let term = trimmed.isEmpty ? "qwen4" : trimmed
                    searchError = "No compatible public MLX models matched “\(term)”. Try “qwen”, “llama”, or click Browse MLX."
                }
            } catch {
                searchError = "Could not reach Hugging Face. Check your internet connection and try again."
            }
        }
    }

    private func inspectRepo(_ repo: String) {
        inspectingRepo = repo
        searchError = nil
        candidate = nil
        Task {
            defer { inspectingRepo = nil }
            do {
                if let def = store.defaultModel, def.repo.caseInsensitiveCompare(repo) == .orderedSame {
                    candidate = def
                } else {
                    candidate = try await ModelSource.resolve("https://huggingface.co/\(repo)")
                }
            } catch {
                if let sourceError = error as? ModelSource.SourceError {
                    searchError = sourceError.localizedDescription
                } else if error is URLError {
                    searchError = "Could not reach Hugging Face. Check your internet connection and try again."
                } else {
                    searchError = ModelSource.SourceError.unavailable.localizedDescription
                }
            }
        }
    }

    private func loadModel(_ model: Manifest.Model) {
        switching = true
        actionStatus = nil
        Task {
            defer { switching = false }
            switch await store.selectModelWithOutcome(model, download: false) {
            case .ready:
                actionStatus = "Loaded \(model.name)."
            case .failed(let message):
                actionStatus = message
            }
        }
    }

    private func sizeString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Compact model-URL selector retained for the first-launch SetupView disclosure.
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
            Text("Try a public MLX model for this launch (Qwen4 default; other architectures are experimental).")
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
                if let model = store.defaultModel,
                   let repo = ModelSource.repositoryOrShorthand(url),
                   repo.caseInsensitiveCompare(model.repo) == .orderedSame {
                    candidate = model
                } else {
                    candidate = try await ModelSource.resolve(url)
                }
            } catch {
                if let sourceError = error as? ModelSource.SourceError {
                    lastError = sourceError.localizedDescription
                } else if error is URLError {
                    lastError = "Could not reach Hugging Face. Check your internet connection and try again."
                } else {
                    lastError = ModelSource.SourceError.unavailable.localizedDescription
                }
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
