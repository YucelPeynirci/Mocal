import AppKit
import SwiftUI

struct MocalSettings: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        Form {
            Section("Model") {
                LabeledContent("Selected model", value: store.selectedModel?.name ?? "—")
                ModelSourceControls()
                switch store.setup {
                case .downloading(let count, let total), .verifying(let count, let total):
                    ProgressView(value: Double(count), total: Double(max(total, 1))) {
                        Text(store.downloadNote ?? (store.setup == .verifying(received: count, total: total)
                             ? "Verifying files…" : "Downloading model…"))
                    }
                case .starting:
                    ProgressView("Starting model…").controlSize(.small)
                case .unavailable(let message), .downloadFailed(let message):
                    Text(message).foregroundStyle(.secondary)
                default:
                    EmptyView()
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
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 460, idealHeight: 575)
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
                .disabled(busy || !store.canSelectModel)
            }
            if let model = store.defaultModel, store.selectedModel?.experimental == true {
                Button("Use Default Model") { select(model, download: false) }
                    .disabled(busy || !store.canSelectModel)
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
