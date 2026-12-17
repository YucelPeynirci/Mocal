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
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            TabBar()
            Divider()
            if let tab = store.tabs.first(where: { $0.id == store.selection }) {
                ChatView(tab: tab).id(tab.id)
            } else {
                Welcome()
            }
            Divider()
            StatusBar()
        }
    }
}

/// Nothing to configure: choose a folder, or pick one used before.
struct Welcome: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Choose a folder to work in").font(.title3)
            Button("Choose Folder…") { store.openFolder() }.buttonStyle(.borderedProminent).controlSize(.large)
            if !store.recents.isEmpty {
                Text("Recent").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                ForEach(store.recents, id: \.self) { path in
                    Button { store.open(path: path) } label: {
                        Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head)
                    }.buttonStyle(.link)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TabBar: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(spacing: 4) {
            ForEach(store.tabs) { tab in
                HStack(spacing: 6) {
                    Text(tab.name).lineLimit(1)
                    if tab.busy { ProgressView().controlSize(.mini) }
                    Button { store.close(tab) } label: { Image(systemName: "xmark").font(.caption2) }
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(store.selection == tab.id ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .onTapGesture { store.selection = tab.id }
            }
            Button { store.openFolder() } label: { Image(systemName: "plus") }.buttonStyle(.plain).padding(.horizontal, 6)
            Spacer()
            if let tab = store.tabs.first(where: { $0.id == store.selection }) { HistoryMenu(tab: tab) }
        }.padding(6)
    }
}

/// Earlier conversations of this folder (stored by the agent, outside the folder).
struct HistoryMenu: View {
    @ObservedObject var tab: ProjectTab
    var body: some View {
        Menu {
            Button("New Chat") { tab.newChat() }
            if !tab.history.isEmpty { Divider() }
            ForEach(tab.history) { h in
                Button(h.title.isEmpty ? "Conversation \(h.updatedAt.prefix(10))" : "\(h.title) · \(h.updatedAt.prefix(10))") { tab.open(h) }
            }
        } label: { Image(systemName: "clock.arrow.circlepath") }
        .menuStyle(.borderlessButton).fixedSize().disabled(!tab.ready || tab.busy)
    }
}

struct ChatView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var tab: ProjectTab
    @State private var draft = ""
    @State private var atBottom = true
    @State private var unseen = false
    private let bottom = "bottom"

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        let rows = chatRows(tab.items)
                        ForEach(rows) { row in
                            RowView(tab: tab, row: row, live: tab.busy && row.id == rows.last?.id)
                        }
                        // Visible only while the view is scrolled to the end.
                        Color.clear.frame(height: 1).id(bottom)
                            .onAppear { atBottom = true; unseen = false }
                            .onDisappear { atBottom = false }
                    }
                    .padding().frame(maxWidth: 820).frame(maxWidth: .infinity)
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
                // Follow new content only when the reader is already at the end.
                .onChange(of: tab.contentVersion) { _, _ in
                    if atBottom { proxy.scrollTo(bottom, anchor: .bottom) } else { unseen = true }
                }
                .onChange(of: tab.sendCount) { _, _ in proxy.scrollTo(bottom, anchor: .bottom) }
            }
            if let request = tab.permission { PermissionBar(tab: tab, request: request) }
            Composer(tab: tab, draft: $draft, submit: submit)
        }
        .task(id: store.setup) {
            await tab.start()
        }
    }
    private func submit() {
        guard tab.ready, !tab.busy, !draft.isEmpty else { return }
        tab.send(draft); draft = ""
    }
}

/// Message field with the reasoning choice and Send/Stop inside one rounded box.
struct Composer: View {
    @ObservedObject var tab: ProjectTab
    @Binding var draft: String
    let submit: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            TextField("Message", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...8)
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
                .disabled(tab.busy)
                .help("How long the model thinks before it answers. Higher levels are slower and can help with harder tasks. Applies to your next message in this tab only.")
                .accessibilityLabel("Reasoning level")
                .accessibilityValue(tab.reasoning.label)
                Spacer()
                if tab.busy {
                    Button { tab.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                        .buttonStyle(.plain).keyboardShortcut(".")
                        .help("Stop (⌘.)").accessibilityLabel("Stop")
                } else {
                    Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.plain).disabled(!tab.ready || draft.isEmpty)
                        .help("Send (Return)").accessibilityLabel("Send")
                }
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
        .frame(maxWidth: 820).frame(maxWidth: .infinity).padding(8)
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
            Text(item.text).textSelection(.enabled).padding(8)
                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            MarkdownView(source: item.text)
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
        HStack {
            Image(systemName: "lock.shield")
            Text(request.title).lineLimit(2).textSelection(.enabled)
            Spacer()
            ForEach(request.options, id: \.id) { o in
                Button(o.name) { tab.answer(o) }.tint(o.kind.hasPrefix("reject") ? .red : nil)
            }
        }.padding(8).background(.yellow.opacity(0.2))
    }
}

/// Minimal local performance indicators; sampled only while the window exists.
struct StatusBar: View {
    @State private var headroom = Headroom.sample()
    var body: some View {
        HStack(spacing: 12) {
            Label(label, systemImage: "memorychip").foregroundStyle(color)
            Text("headroom \(gib(headroom.availableBytes)) GiB")
            Text("swap \(gib(headroom.swapUsedBytes)) GiB")
            Spacer()
        }.font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                headroom = Headroom.sample()
            }
        }
    }
    private var label: String { headroom.pressure == .normal ? "normal" : headroom.pressure == .warning ? "warning" : "critical" }
    private var color: Color { headroom.pressure == .normal ? .green : headroom.pressure == .warning ? .orange : .red }
    private func gib(_ b: UInt64) -> String { String(format: "%.1f", Double(b) / 1_073_741_824) }
}

/// First launch and every state before chat is possible. One model, no options.
struct SetupView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 14) {
            switch store.setup {
            case .checking, .starting:
                ProgressView()
                Text(store.setup == .starting ? "Getting the assistant ready…" : "Checking…")
            case .needsConsent(let total, let remaining, let free):
                let short = Readiness.diskShortfall(remaining: remaining, free: free)
                Text("Download the AI model").font(.title2)
                Text("Mocal runs entirely on your Mac. It needs a one-time download of \(size(total)) (\(size(remaining)) still to go). Free disk space: \(size(free)).")
                    .multilineTextAlignment(.center).frame(maxWidth: 420)
                if short > 0 {
                    Text("Free up at least \(size(short)) of disk space, then try again.").foregroundStyle(.orange)
                    Button("Check Again") { Task { await store.prepare() } }
                } else {
                    Button("Download") { store.startDownload() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            case .downloading(let received, let total):
                Text("Downloading the AI model").font(.title2)
                ProgressView(value: Double(received), total: Double(max(total, 1))).frame(maxWidth: 360)
                Text("\(size(received)) of \(size(total))").font(.callout).foregroundStyle(.secondary)
                if let note = store.downloadNote { Text(note).font(.callout).foregroundStyle(.orange) }
                Text("You can keep using your Mac. The download continues in the background and can be paused.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                Button("Pause") { store.cancelDownload() }
            case .verifying:
                ProgressView()
                Text("Checking the download…")
            case .downloadFailed(let why):
                Text("The download stopped").font(.title2)
                Text(why).foregroundStyle(.orange).multilineTextAlignment(.center).frame(maxWidth: 420)
                Button("Resume") { store.startDownload() }.buttonStyle(.borderedProminent)
            case .unavailable(let why):
                Text("The assistant can't start yet").font(.title2)
                Text(why).multilineTextAlignment(.center).frame(maxWidth: 420)
                Button("Try Again") { Task { await store.retry() } }.buttonStyle(.borderedProminent)
            case .ready, .external:
                EmptyView()
            }
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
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
