import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 0) {
            UpdateBanner(updater: store.updater) {
                store.tabs.forEach { $0.close() }
                store.engine.stop()
            }
            if store.setup == .ready || store.setup == .external { workspace } else { SetupView() }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                SettingsLink { Label("Settings", systemImage: "gearshape") }
                    .help("Open Mocal Settings")
            }
        }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            if let tab = store.tabs.first(where: { $0.id == store.selection }) {
                TabBar()
                Divider()
                ChatView(tab: tab).id(tab.id)
            } else {
                Welcome()
            }
            Divider()
            StatusBar(tab: store.tabs.first(where: { $0.id == store.selection }), engine: store.engine)
        }
    }
}

/// Nothing to configure: choose a folder, or pick one used before.
struct Welcome: View {
    @EnvironmentObject var store: Store
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                contents.padding(28).frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    private var contents: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text("Choose a folder to get started").font(.title2.weight(.semibold))
                Text("Ask questions about the files in that folder or get help working on them.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button { store.openFolder() } label: {
                Label("Open Folder…", systemImage: "folder")
            }.buttonStyle(.borderedProminent).controlSize(.large)
            if !store.recents.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent Folders").font(.headline).padding(.bottom, 4)
                    ForEach(store.recents, id: \.self) { path in
                        Button { store.open(path: path) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(URL(fileURLWithPath: path).lastPathComponent).fontWeight(.medium)
                                    Text((path as NSString).abbreviatingWithTildeInPath)
                                        .font(.caption).foregroundStyle(.secondary).truncationMode(.head)
                                }.lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 5)
                        }.buttonStyle(.bordered).help(path)
                    }
                }.frame(maxWidth: 380)
            }
        }
    }
}

struct TabBar: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(store.tabs) { tab in
                            FolderTabButton(tab: tab).id(tab.id)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: store.selection, initial: true) {
                    if let selection = store.selection { proxy.scrollTo(selection) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                    if let selection = store.selection { proxy.scrollTo(selection) }
                }
            }
            .frame(height: 28)
            Button { store.openFolder() } label: { Image(systemName: "folder.badge.plus") }
                .help("Open Folder (⌘O)").accessibilityLabel("Open Folder")
            if let tab = store.tabs.first(where: { $0.id == store.selection }) {
                Button { NSWorkspace.shared.open(tab.folder) } label: { Image(systemName: "folder") }
                    .help("Open in Finder").accessibilityLabel("Open in Finder")
                ChatControls(tab: tab)
            }
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }
}

private struct FolderTabButton: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var tab: ProjectTab
    private var selected: Bool { store.selection == tab.id }

    var body: some View {
        HStack(spacing: 2) {
            Button { store.selection = tab.id } label: {
                HStack(spacing: 5) {
                    if tab.busy { ProgressView().controlSize(.mini).accessibilityLabel("Working") }
                    else { Image(systemName: "folder").foregroundStyle(.secondary) }
                    Text(tab.name).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                }.frame(maxWidth: 145, alignment: .leading)
                    .padding(.leading, 8).frame(height: 28).contentShape(Rectangle())
            }
            .help(tab.folder.path)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            Button { store.close(tab) } label: {
                Image(systemName: "xmark").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .help("Close \(tab.name)").accessibilityLabel("Close \(tab.name)")
        }
        .buttonStyle(.plain)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Earlier conversations of this folder (stored by the agent, outside the folder).
struct ChatControls: View {
    @ObservedObject var tab: ProjectTab

    var body: some View {
        HStack(spacing: 8) {
            Button { tab.newChat() } label: { Image(systemName: "square.and.pencil") }
                .help("New Chat (⌘N)").accessibilityLabel("New Chat").keyboardShortcut("n")
            history
        }.disabled(!tab.ready || tab.busy)
    }

    private var history: some View {
        Menu {
            ForEach(tab.history) { h in
                Button(h.title.isEmpty ? "Conversation \(h.updatedAt.prefix(10))" : "\(h.title) · \(h.updatedAt.prefix(10))") { tab.open(h) }
            }
        } label: { Image(systemName: "clock.arrow.circlepath") }
        .help("Chat History").accessibilityLabel("Chat History")
        .menuStyle(.borderlessButton).fixedSize().disabled(tab.history.isEmpty)
    }
}

struct ChatView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var tab: ProjectTab
    @State private var atBottom = true
    @State private var unseen = false
    private let bottom = "bottom"

    static let columnWidth: CGFloat = 780
    static let horizontalPadding: CGFloat = 20

    private var waitingForReply: Bool {
        guard tab.busy, tab.permission == nil else { return false }
        if case .user = tab.items.last?.kind { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            if tab.items.isEmpty && !tab.busy {
                VStack(spacing: 8) {
                    if tab.ready {
                        Image(systemName: "bubble.left").font(.system(size: 28)).foregroundStyle(Color.accentColor)
                        Text("Chat in \(tab.name)").font(.title2.weight(.semibold)).lineLimit(2)
                        Text("Ask a question about this folder or describe what you’d like done.")
                            .foregroundStyle(.secondary)
                    } else if !tab.needsReconnect {
                        ProgressView().controlSize(.small)
                        Text("Opening \(tab.name)…").foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                transcript
            }
            if tab.needsReconnect {
                HStack {
                    Label("This chat was disconnected.", systemImage: "exclamationmark.circle")
                    Spacer()
                    Button("Reconnect") { Task { await tab.start() } }
                }
                .padding(10)
                .background(.background.secondary)
            }
            if let request = tab.permission {
                PermissionBar(tab: tab, request: request)
                    .frame(maxWidth: Self.columnWidth).frame(maxWidth: .infinity)
                    .padding(.horizontal, Self.horizontalPadding)
            }
            Composer(tab: tab, draft: $tab.draft, submit: submit)
        }
        .task(id: store.setup) {
            await tab.start()
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let rows = tab.rows
                    let lastID = rows.last?.id
                    ForEach(rows) { row in
                        RowView(tab: tab, row: row, live: tab.busy && row.id == lastID)
                            .padding(.bottom, row.id != lastID || waitingForReply ? 11 : 0)
                    }
                    if waitingForReply {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text("Preparing a reply…")
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    // Visible only while the view is scrolled to the end.
                    Color.clear.frame(height: 1).id(bottom)
                        .onAppear { atBottom = true; unseen = false }
                        .onDisappear { atBottom = false }
                }
                .frame(maxWidth: Self.columnWidth).frame(maxWidth: .infinity)
                .padding(.horizontal, Self.horizontalPadding).padding(.vertical, 10)
            }
            .overlay(alignment: .bottom) {
                if !atBottom {
                    Button { proxy.scrollTo(bottom, anchor: .bottom) } label: {
                        Label(unseen ? "New messages" : "Latest", systemImage: "arrow.down")
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small).shadow(radius: 2).padding(8)
                    .accessibilityHint("Scrolls to the end of the conversation")
                }
            }
            .onAppear { proxy.scrollTo(bottom, anchor: .bottom) }
            // Follow new content only when the reader is already at the end.
            .onChange(of: tab.contentVersion) { _, _ in
                if atBottom { proxy.scrollTo(bottom, anchor: .bottom) } else { unseen = true }
            }
            .onChange(of: tab.sendCount) { _, _ in proxy.scrollTo(bottom, anchor: .bottom) }
        }
    }
    private func submit() {
        guard tab.ready, !tab.busy, !tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        tab.send(tab.draft)
        tab.draft = ""
    }
}

/// Message field with the reasoning choice and Send/Stop inside one rounded box.
struct Composer: View {
    @ObservedObject var tab: ProjectTab
    @Binding var draft: String
    let submit: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            TextField(tab.busy ? "Draft your next message" : "Message \(tab.name)", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).font(.body)
                .padding(.vertical, 3)
                .onSubmit(submit).disabled(!tab.ready)
            HStack {
                Menu {
                    Picker("Reasoning", selection: $tab.reasoning) {
                        ForEach(ReasoningLevel.allCases) { Text($0.label).tag($0) }
                    }.pickerStyle(.inline)
                } label: {
                    Label("Reasoning: \(tab.reasoning.label)", systemImage: "brain")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(!tab.ready || tab.busy)
                .help("How long the model thinks before it answers. Higher levels are slower and can help with harder tasks. Applies to your next message in this tab only.")
                .accessibilityLabel("Reasoning level")
                .accessibilityValue(tab.reasoning.label)
                Spacer()
                if tab.busy {
                    Button { tab.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).keyboardShortcut(".")
                        .help("Stop (⌘.)")
                } else {
                    Button(action: submit) { Label("Send", systemImage: "arrow.up") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!tab.ready || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Send message")
                }
            }
        }
        .controlSize(.regular)
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary))
        .frame(maxWidth: ChatView.columnWidth).frame(maxWidth: .infinity)
        .padding(.horizontal, ChatView.horizontalPadding).padding(.vertical, 10)
    }
}

struct RowView: View {
    @ObservedObject var tab: ProjectTab
    let row: ChatRow
    let live: Bool
    var body: some View {
        switch row {
        case .item(let item): ItemView(item: item).id(item.id)
        case .activity(let group): ActivityView(tab: tab, group: group, live: live).id(group.id)
        }
    }
}

struct ItemView: View {
    let item: ChatItem
    var body: some View {
        switch item.kind {
        case .user:
            Text(item.text).textSelection(.enabled).lineSpacing(2)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 540, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("You: \(item.text)")
        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                Text("Mocal").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                MarkdownView(source: item.text)
            }
        case .notice:
            Text(item.text).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
        case .thought, .tool:
            EmptyView()   // folded into an ActivityGroup by chatRows
        }
    }
}

/// A run of tool calls and thoughts: one closed line, every detail inside.
struct ActivityView: View {
    @ObservedObject var tab: ProjectTab
    let group: ActivityGroup
    let live: Bool
    private var open: Bool { tab.expanded.contains(group.id) }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if open { tab.expanded.remove(group.id) } else { tab.expanded.insert(group.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.caption2.bold())
                    if live { ProgressView().controlSize(.small) }
                    else { Image(systemName: group.failed > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
                            .foregroundStyle(group.failed > 0 ? Color.red : Color.secondary) }
                    Text(group.summary(live: live)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(group.failed > 0 ? Color.red : Color.secondary)
                    Spacer(minLength: 0)
                }
                .font(.callout).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(group.summary(live: live))
            .accessibilityValue(open ? "expanded" : "collapsed")
            .accessibilityHint(open ? "Hides the details" : "Shows each action and its output")
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(group.entries) { entry in
                        switch entry.kind {
                        case .tool(let a): ToolDetail(tool: a)
                        case .thought: ThoughtDetail(text: entry.text)
                        default: EmptyView()
                        }
                    }
                }
                .padding(.leading, 18)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ToolDetail: View {
    let tool: ToolActivity
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: tool.status == "completed" ? "checkmark.circle" : tool.status == "failed" ? "xmark.octagon.fill" : "gearshape")
                    .foregroundStyle(tool.status == "failed" ? Color.red : Color.secondary)
                Text(tool.title).font(.callout.weight(.medium)).textSelection(.enabled)
                Text(tool.status).font(.caption).foregroundStyle(tool.status == "failed" ? Color.red : Color.secondary)
            }
            .accessibilityElement(children: .combine)
            OutputBox(text: tool.output.isEmpty ? "No output" : tool.output)
        }
    }
}

struct ThoughtDetail: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Thinking", systemImage: "brain").font(.callout.weight(.medium)).foregroundStyle(.secondary)
            OutputBox(text: text, mono: false)
        }
    }
}

/// Selectable text in a bounded, scrollable box. Very long output shows its
/// start first; "Show all" reveals the rest (nothing is discarded).
struct OutputBox: View {
    let text: String
    var mono = true
    @State private var all = false
    private static let preview = 4000
    var body: some View {
        let long = text.count > Self.preview
        let shown = long && !all ? String(text.prefix(Self.preview)) : text
        VStack(alignment: .leading, spacing: 2) {
            ScrollView(.vertical) {
                Text(shown).font(mono ? .system(.caption, design: .monospaced) : .caption)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            .frame(maxHeight: all ? 420 : 160)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            if long {
                Button(all ? "Show less" : "Show all (\(text.count) characters)") { all.toggle() }
                    .buttonStyle(.link).font(.caption)
            }
        }
    }
}

struct PermissionBar: View {
    @ObservedObject var tab: ProjectTab
    let request: ACPClient.PermissionRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Permission required", systemImage: "lock.shield").font(.headline)
            Text(request.title).textSelection(.enabled).accessibilityLabel(request.title)
            ViewThatFits(in: .horizontal) {
                HStack { options }
                VStack(alignment: .leading) { options }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.yellow.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.yellow.opacity(0.24)))
    }

    private var options: some View {
        ForEach(request.options, id: \.id) { option in
            Button(option.name) { tab.answer(option) }
                .buttonStyle(.bordered)
        }
    }
}

/// Minimal local performance indicators; sampled only while the window exists.
struct StatusBar: View {
    let tab: ProjectTab?
    @ObservedObject var engine: Engine
    @State private var headroom = Headroom.sample()
    @State private var performance: InferencePerformance?
    var body: some View {
        ViewThatFits(in: .horizontal) {
            indicators(showMemoryDetails: true)
            indicators(showMemoryDetails: false)
        }
        .font(.caption).monospacedDigit().padding(.horizontal, 12).padding(.vertical, 6)
        .task(id: engine.state) {
            while !Task.isCancelled {
                headroom = Headroom.sample()
                performance = engine.latestPerformance()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func indicators(showMemoryDetails: Bool) -> some View {
        HStack(spacing: 12) {
            Label(label, systemImage: "memorychip").foregroundStyle(color)
                .help("Memory pressure: \(label). Available: \(gib(headroom.availableBytes)) GiB. Swap: \(gib(headroom.swapUsedBytes)) GiB.")
            if showMemoryDetails {
                Text("headroom \(gib(headroom.availableBytes)) GiB")
                Text("swap \(gib(headroom.swapUsedBytes)) GiB")
            }
            Spacer(minLength: 8)
            if let tab { ContextIndicator(tab: tab).fixedSize(horizontal: true, vertical: false) }
            if engine.state == .ready {
                Divider().frame(height: 12)
                rate("Prefill", performance?.prefill)
                    .help("Uncached prompt tokens per second in the latest completed model call across all folders.")
                rate("Decode", performance?.decode)
                    .help("Generated tokens per second after the first token in the latest completed model call across all folders.")
            }
        }
    }

    private func rate(_ label: String, _ value: Double?) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value.map { "\($0.formatted(.number.precision(.fractionLength(1)))) tok/s" } ?? "—")
        }.fixedSize(horizontal: true, vertical: false).accessibilityElement(children: .combine)
    }

    private var label: String { headroom.pressure == .normal ? "normal" : headroom.pressure == .warning ? "warning" : "critical" }
    private var color: Color { headroom.pressure == .normal ? .green : headroom.pressure == .warning ? .orange : .red }
    private func gib(_ b: UInt64) -> String { String(format: "%.1f", Double(b) / 1_073_741_824) }
}

/// This tab's context: updated only by the agent's usage events, no polling.
struct ContextIndicator: View {
    @ObservedObject var tab: ProjectTab
    var body: some View {
        let text = contextLabel(tab.context)
        Label(text, systemImage: tab.context?.compacting == true ? "arrow.triangle.2.circlepath" : "text.alignleft")
            .foregroundStyle(tab.context?.compacting == true ? Color.orange : Color.secondary)
            .help("Tokens in this chat's context and the window the agent works within. Older messages are summarized automatically when the window fills. “~” marks a count estimated after summarizing; “unknown” means the agent has not reported yet.")
            .accessibilityLabel(text)
    }
}

/// First launch and the states before chat is available.
struct SetupView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                setupContent.frame(minHeight: geometry.size.height)
            }
        }
    }

    private var setupContent: some View {
        VStack(spacing: 16) {
            switch store.setup {
            case .checking, .starting:
                ProgressView()
                Text(store.setup == .starting ? "Getting the assistant ready…" : "Checking…")
            case .needsConsent(let total, let remaining, let free):
                let short = Readiness.diskShortfall(remaining: remaining, free: free)
                heading("Download the AI model", icon: "arrow.down.to.line")
                Text("After this one-time download, Mocal runs on your Mac and can work offline.")
                    .foregroundStyle(.secondary)
                VStack(spacing: 8) {
                    if let model = store.selectedModel {
                        Text(model.name).font(.callout.weight(.medium))
                    }
                    sizeRow("Model size", total)
                    if remaining < total { sizeRow("Still to download", remaining) }
                    Divider()
                    sizeRow("Available disk space", free)
                }
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                if short > 0 {
                    Label("Free up at least \(size(short)), then check again.", systemImage: "exclamationmark.triangle")
                    Button("Check Again") { Task { await store.prepare() } }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else {
                    Button(remaining < total ? "Resume Download" : "Download Model") { store.startDownload() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            case .downloading(let received, let total):
                heading("Downloading the AI model", icon: "arrow.down.to.line")
                ProgressView(value: Double(received), total: Double(max(total, 1))) {
                    Text("\(size(received)) of \(size(total))").monospacedDigit()
                }
                if let note = store.downloadNote { Text(note).font(.callout).foregroundStyle(.orange) }
                Text("You can keep using your Mac. If you pause, Mocal keeps what’s already downloaded.")
                    .foregroundStyle(.secondary)
                Button("Pause Download") { store.cancelDownload() }
            case .verifying(let received, let total):
                heading("Downloading the AI model", icon: "arrow.down.to.line")
                ProgressView(value: Double(received), total: Double(max(total, 1))) {
                    Text("\(size(received)) of \(size(total))").monospacedDigit()
                }
                Text("Checking the file that just finished. The download continues right after.")
                    .foregroundStyle(.secondary)
                Button("Pause Download") { store.cancelDownload() }
            case .downloadFailed(let why):
                heading("The download stopped", icon: "exclamationmark.triangle")
                Text(why).foregroundStyle(.secondary)
                Button("Resume Download") { store.startDownload() }.buttonStyle(.borderedProminent)
            case .unavailable(let why):
                heading("The assistant can't start yet", icon: "exclamationmark.triangle")
                Text(why).foregroundStyle(.secondary)
                Button("Try Again") { Task { await store.retry() } }.buttonStyle(.borderedProminent)
            case .ready, .external:
                EmptyView()
            }
            if store.canSelectModel {
                DisclosureGroup("Model source") {
                    ModelSourceControls().padding(.top, 8)
                }
                .font(.callout)
                .multilineTextAlignment(.leading)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func heading(_ title: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 24, weight: .medium)).foregroundStyle(Color.accentColor)
                .frame(width: 54, height: 54)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        }
    }

    private func sizeRow(_ title: String, _ bytes: Int64) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(size(bytes)).monospacedDigit().fontWeight(.medium)
        }.accessibilityElement(children: .combine)
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// Non-blocking launch update bar with one-click download, verify, replace and relaunch.
struct UpdateBanner: View {
    @ObservedObject var updater: AppUpdater
    var beforeReplace: () -> Void

    var body: some View {
        if !updater.dismissed {
            switch updater.state {
            case .idle, .checking:
                EmptyView()
            case .available(let release):
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                    Text("Mocal v\(release.version.string) is available.")
                        .font(.callout)
                    Spacer()
                    Button("Update Now") { updater.install(release, beforeReplace: beforeReplace) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    Button { updater.dismissed = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.10))
                Divider()
            case .updating(let status):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status).font(.callout)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            case .failed(let release, let message):
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Update failed: \(message)").font(.callout).lineLimit(1)
                    Spacer()
                    Button("Retry") { updater.install(release, beforeReplace: beforeReplace) }
                        .buttonStyle(.bordered).controlSize(.small)
                    Button { updater.dismissed = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.orange.opacity(0.10))
                Divider()
            }
        }
    }
}
