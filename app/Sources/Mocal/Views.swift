import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 0) {
            UpdateBanner(updater: store.updater, canInstall: store.canUpdate, canReplace: { store.canUpdate }, replacing: { store.replacingApp = $0 })
            if store.setup == .ready || store.setup == .external { workspace } else { SetupView() }
        }
        .disabled(store.replacingApp)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                SettingsLink { Label("Settings", systemImage: "gearshape") }
                    .help("Open Mocal Settings")
            }
        }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            if let notice = store.engineNotice {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(notice).font(.callout)
                    Spacer()
                    if store.engine.state == .starting {
                        ProgressView().controlSize(.small)
                    } else {
                        if let def = store.defaultModel, store.selectedModel?.experimental == true {
                            Button("Use Default Model") { Task { _ = await store.selectModel(def, download: false) } }
                                .controlSize(.small)
                                .disabled(store.hasBusyTabs)
                        }
                        Button("Restart Model") { Task { _ = await store.restartEngine() } }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .disabled(store.hasBusyTabs)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }
            if let tab = store.selectedTab {
                TabBar()
                Divider()
                ChatView(tab: tab).id(tab.id)
            } else {
                Welcome()
            }
            Divider()
            StatusBar(tab: store.selectedTab, engine: store.engine,
                      activeModelName: store.selectedModel?.name,
                      switchingModelName: store.switchingToModelName)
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
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            FolderDrop.handle(providers) { url in store.open(path: url.path) }
        }
    }

    private var contents: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 68, height: 68)
                    .accessibilityHidden(true)
                Text("Choose a folder to get started").font(.title2.weight(.semibold))
                Text("Ask questions about your files or drop a folder here.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }

            Button { store.openFolder() } label: {
                Label("Open Folder…", systemImage: "folder")
            }
            .buttonStyle(.borderedProminent).controlSize(.large)

            if let model = store.selectedModel ?? store.defaultModel {
                let extraCount = store.installedOptionalModels.count
                HStack(spacing: 8) {
                    Circle()
                        .fill(store.engine.state == .ready ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(model.name)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if extraCount > 0 {
                        Text("+\(extraCount) more")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Divider().frame(height: 11)
                    SettingsLink {
                        Text("Manage…").font(.caption)
                    }
                    .buttonStyle(.link)
                }
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(.background.secondary, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary))
                .help("Active local model. New chats start with the default model; manage additional Hugging Face models in Settings.")
            }

            if let notice = store.recentNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }

            if !store.recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Recent Folders").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear") { store.clearRecents() }
                            .buttonStyle(.link).font(.caption)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(store.recents.enumerated()), id: \.element) { idx, path in
                            HStack(spacing: 6) {
                                Button { store.open(path: path) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(URL(fileURLWithPath: path).lastPathComponent).fontWeight(.medium)
                                            Text((path as NSString).abbreviatingWithTildeInPath)
                                                .font(.caption).foregroundStyle(.secondary).truncationMode(.head)
                                        }.lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(path)
                                Button { store.removeRecent(path) } label: {
                                    Image(systemName: "xmark").font(.caption2).foregroundStyle(.secondary)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .padding(.trailing, 6)
                                .help("Remove from Recent Folders")
                                .accessibilityLabel("Remove \(URL(fileURLWithPath: path).lastPathComponent) from recent folders")
                            }
                            if idx < store.recents.count - 1 { Divider().padding(.leading, 36) }
                        }
                    }
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
                }
                .frame(maxWidth: 440)
            }

            Text("⌘O Open Folder  ·  ⌘, Settings")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

struct TabBar: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let names = store.tabDisplayNames
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(store.tabs) { tab in
                            FolderTabButton(tab: tab, displayName: names[tab.folder] ?? tab.name).id(tab.id)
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
            if let tab = store.selectedTab {
                Button { NSWorkspace.shared.open(tab.folder) } label: { Image(systemName: "folder") }
                    .help("Open in Finder").accessibilityLabel("Open in Finder")
                ChatControls(tab: tab)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            FolderDrop.handle(providers) { url in store.open(path: url.path) }
        }
    }
}

private struct FolderTabButton: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var tab: ProjectTab
    let displayName: String
    private var selected: Bool { store.selection == tab.id }

    var body: some View {
        HStack(spacing: 2) {
            Button { store.selection = tab.id } label: {
                HStack(spacing: 5) {
                    if tab.permission != nil {
                        Image(systemName: "lock.shield.fill").foregroundStyle(.orange)
                            .accessibilityLabel("Permission required")
                    } else if tab.busy {
                        ProgressView().controlSize(.mini).accessibilityLabel("Working")
                    } else {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                    }
                    Text(displayName).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                }.frame(maxWidth: 165, alignment: .leading)
                    .padding(.leading, 8).frame(height: 28).contentShape(Rectangle())
            }
            .help(tab.permission != nil ? "Permission required — \(tab.folder.path)" : tab.folder.path)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            Button { store.requestClose(tab) } label: {
                Image(systemName: "xmark").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .help("Close \(displayName) (⌘W)").accessibilityLabel("Close \(displayName)")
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
        }.disabled(!tab.ready || tab.busy || tab.loadingConversation)
    }

    private var history: some View {
        Menu {
            ForEach(tab.history) { h in
                let title = h.title.isEmpty ? "Conversation \(h.updatedAt.prefix(10))" : "\(h.title) · \(h.updatedAt.prefix(10))"
                Button { tab.open(h) } label: {
                    if h.id == tab.currentSessionID {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: { Image(systemName: "clock.arrow.circlepath") }
        .help("Chat History").accessibilityLabel("Chat History")
        .menuStyle(.borderlessButton).fixedSize().disabled(tab.history.isEmpty)
    }
}

struct ChatView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var tab: ProjectTab
    @StateObject private var scroll = ScrollState()
    @State private var unseen = false
    @FocusState private var composerFocused: Bool

    static let columnWidth: CGFloat = 780
    static let horizontalPadding: CGFloat = 20

    private var waitingText: String {
        store.tabs.contains { $0.id != tab.id && $0.busy }
            ? "Preparing a reply… Another chat is also working, so this can take longer."
            : "Preparing a reply…"
    }

    private var waitingForReply: Bool {
        guard tab.busy, tab.permission == nil else { return false }
        if case .user = tab.items.last?.kind { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            if tab.loadingConversation {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading conversation…").foregroundStyle(.secondary)
                }.multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if tab.items.isEmpty && !tab.busy {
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
            Composer(tab: tab, draft: $tab.draft, focused: $composerFocused, submit: submit)
        }
        .task(id: store.setup) {
            await tab.start()
            if tab.ready { composerFocused = true }
        }
        .onChange(of: tab.ready) { _, ready in if ready { composerFocused = true } }
        .onChange(of: tab.conversationCount) { _, _ in if tab.ready { composerFocused = true } }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                let rows = tab.rows
                let lastID = rows.last?.id
                ForEach(rows) { row in
                    RowView(row: row, live: tab.busy && row.id == lastID,
                            open: tab.expanded.contains(row.id), toggle: toggle)
                        .equatable()
                        .padding(.bottom, row.id != lastID || waitingForReply ? 11 : 0)
                }
                if waitingForReply {
                    if let started = tab.turnStartedAt {
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            let elapsed = Int(max(0, context.date.timeIntervalSince(started)))
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small).accessibilityHidden(true)
                                Text(waitingText + (elapsed >= 5 ? " (\(elapsed)s)" : ""))
                                    .monospacedDigit()
                            }
                            .font(.callout).foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text(waitingText)
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: Self.columnWidth).frame(maxWidth: .infinity)
            .padding(.horizontal, Self.horizontalPadding).padding(.vertical, 10)
            // Follows growing content only while the reader is at the end.
            .background(ScrollAnchor(state: scroll))
        }
        .overlay(alignment: .bottom) {
            if !scroll.pinned {
                Button { scroll.pin() } label: {
                    Label(unseen ? "New messages" : "Latest", systemImage: "arrow.down")
                }
                .buttonStyle(.borderedProminent).controlSize(.small).shadow(radius: 2).padding(8)
                .accessibilityHint("Scrolls to the end of the conversation")
            }
        }
        .onChange(of: tab.contentVersion) { _, _ in if !scroll.pinned { unseen = true } }
        .onChange(of: scroll.pinned) { _, pinned in if pinned { unseen = false } }
        .onChange(of: tab.sendCount) { _, _ in scroll.pin() }
        .onChange(of: tab.conversationCount) { _, _ in scroll.pin() }   // fresh conversation: pinned at the end
        .onAppear { scroll.pin() }        // initial load: pinned at the bottom
    }

    private func toggle(_ id: UUID) {
        if tab.expanded.contains(id) { tab.expanded.remove(id) } else {
            tab.expanded.insert(id)
            scroll.release()   // keep the opened details where the reader is looking
        }
    }

    private func submit() {
        guard tab.ready, !tab.busy, !tab.loadingConversation, !tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        tab.send(tab.draft)
        tab.draft = ""
    }
}

/// Message field with the model & reasoning choices and Send/Stop inside one rounded box.
struct Composer: View {
    @EnvironmentObject var store: Store
    @ObservedObject var tab: ProjectTab
    @Binding var draft: String
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void

    private var selectedModelLabel: String {
        if let id = tab.selectedModelID,
           let model = store.installedModel(forID: id) {
            return model.name
        }
        return store.defaultModel?.name ?? "Default"
    }

    var body: some View {
        VStack(spacing: 6) {
            TextField(tab.busy ? "Draft your next message" : "Message \(tab.name)", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).font(.body)
                .focused(focused)
                .padding(.vertical, 3)
                .onSubmit(submit).disabled(!tab.ready || tab.loadingConversation)
            HStack(spacing: 12) {
                Menu {
                    Picker("Reasoning", selection: $tab.reasoning) {
                        ForEach(ReasoningLevel.allCases) { Text($0.label).tag($0) }
                    }.pickerStyle(.inline)
                } label: {
                    Label("Reasoning: \(tab.reasoning.label)", systemImage: "brain")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(!tab.ready || tab.busy || tab.loadingConversation)
                .help("How long the model thinks before it answers. Higher levels are slower and can help with harder tasks. Applies to your next message in this tab only.")
                .accessibilityLabel("Reasoning level")
                .accessibilityValue(tab.reasoning.label)

                if store.defaultModel != nil {
                    Menu {
                        Button {
                            tab.selectedModelID = nil
                        } label: {
                            let label = "\(store.defaultModel?.name ?? "Default") (Default)"
                            if tab.selectedModelID == nil {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                        if !store.installedOptionalModels.isEmpty {
                            Divider()
                            ForEach(store.installedOptionalModels) { model in
                                Button {
                                    tab.selectedModelID = model.directoryName
                                } label: {
                                    if tab.selectedModelID == model.directoryName {
                                        Label(model.name, systemImage: "checkmark")
                                    } else {
                                        Text(model.name)
                                    }
                                }
                            }
                        }
                        Divider()
                        Text("Download more MLX models in Settings (⌘,)")
                    } label: {
                        Label(selectedModelLabel, systemImage: "cpu")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(maxWidth: 220, alignment: .leading)
                    .disabled(!tab.ready || tab.busy || tab.loadingConversation)
                    .help("Model used for this chat. New chats start with the default model; switching models happens automatically when you send your next message.")
                    .accessibilityLabel("Chat model")
                    .accessibilityValue(selectedModelLabel)
                }

                Spacer()
                if tab.busy {
                    Button { tab.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).keyboardShortcut(".")
                        .help("Stop (⌘.)")
                } else {
                    Button(action: submit) { Label("Send", systemImage: "arrow.up") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!tab.ready || tab.loadingConversation || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Send message (Return; Option+Return for new line)")
                }
            }
        }
        .controlSize(.regular)
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary))
        .frame(maxWidth: ChatView.columnWidth).frame(maxWidth: .infinity)
        .padding(.horizontal, ChatView.horizontalPadding).padding(.vertical, 10)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            FolderDrop.handleAnyFile(providers) { url in
                let prefix = draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") ? "" : " "
                draft += prefix + url.path
            }
        }
    }
}

struct RowView: View, Equatable {
    let row: ChatRow
    let live: Bool
    let open: Bool
    let toggle: (UUID) -> Void
    static func == (a: RowView, b: RowView) -> Bool { a.row == b.row && a.live == b.live && a.open == b.open }
    var body: some View {
        switch row {
        case .item(let item): ItemView(item: item, live: live).id(item.id)
        case .activity(let group): ActivityView(group: group, live: live, open: open, toggle: toggle).id(group.id)
        }
    }
}

struct ItemView: View {
    let item: ChatItem
    var live: Bool = false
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
            let codeBlocks: [(String, String)] = live ? [] : Markdown.blocks(item.text).compactMap { block -> (String, String)? in
                guard case .code(let lang) = block.kind else { return nil }
                return (lang, String(block.text.characters))
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Mocal").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if live { ProgressView().controlSize(.mini).accessibilityLabel("Writing reply") }
                    else {
                        CopyButton(text: item.text)
                        if codeBlocks.count == 1 {
                            CopyCodeButton(code: codeBlocks[0].1, label: codeBlocks[0].0)
                        } else if codeBlocks.count > 1 {
                            Menu {
                                ForEach(Array(codeBlocks.enumerated()), id: \.offset) { idx, pair in
                                    Button(pair.0.isEmpty ? "Code block \(idx + 1)" : "Block \(idx + 1) (\(pair.0))") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(pair.1, forType: .string)
                                    }
                                }
                            } label: {
                                Label("Copy code", systemImage: "curlybraces").font(.caption)
                            }
                            .menuStyle(.borderlessButton).fixedSize()
                            .foregroundStyle(.secondary)
                            .help("Copy a code block from this reply")
                        }
                    }
                }
                SelectableText(text: Markdown.attributed(item.text, live: live))
                    .frame(maxWidth: .infinity, alignment: .leading)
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
    let group: ActivityGroup
    let live: Bool
    let open: Bool
    let toggle: (UUID) -> Void
    var body: some View {
        let summary = group.summary(live: live)
        VStack(alignment: .leading, spacing: 6) {
            Button { toggle(group.id) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.caption2.bold())
                    if live { ProgressView().controlSize(.small) }
                    else { Image(systemName: "checkmark.circle").foregroundStyle(Color.secondary) }
                    Text(summary).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.secondary)
                    Spacer(minLength: 0)
                }
                .font(.callout).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(summary)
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

/// Selectable text, a few lines first. It never scrolls on its own, so the
/// mouse wheel always moves the conversation; "Show all" reveals the rest
/// (very large output is cut on screen and stays fully copyable).
struct OutputBox: View {
    let text: String
    var mono = true
    @State private var all = false
    private static let previewCharacters = 4000
    private static let previewLines = 10
    private static let screenCharacters = 100_000
    var body: some View {
        let big = text.utf8.count > Self.screenCharacters
        let lines = text.utf8.prefix(Self.previewCharacters * 4).reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        let long = lines >= Self.previewLines || text.utf8.count > Self.previewCharacters
        let shown: String = !long || !all ? String(text.prefix(Self.previewCharacters))
            : big ? String(text.prefix(Self.screenCharacters)) : text
        VStack(alignment: .leading, spacing: 2) {
            Text(shown).font(mono ? .system(.caption, design: .monospaced) : .caption)
                .lineLimit(all || !long ? nil : Self.previewLines)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(6)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 12) {
                if long {
                    Button(all ? "Show less" : "Show all") { all.toggle() }
                }
                if !text.isEmpty && text != "No output" {
                    Button(big ? "Copy all (\(text.count) characters)" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            }.buttonStyle(.link).font(.caption)
        }
    }
}

struct PermissionBar: View {
    @ObservedObject var tab: ProjectTab
    let request: ACPClient.PermissionRequest
    /// A command that leaves the shell sandbox: shown in red, asked every time.
    private var outsideSandbox: Bool { request.title.hasPrefix("outside the sandbox:") }
    private var tone: Color { outsideSandbox ? .red : .yellow }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(outsideSandbox ? "Leave the sandbox?" : "Permission required",
                  systemImage: outsideSandbox ? "exclamationmark.shield" : "lock.shield").font(.headline)
            // The whole command is shown, never cut with "…". A long one scrolls, so the
            // buttons stay in the window.
            if request.title.count > 600 || request.title.filter(\.isNewline).count > 7 {
                ScrollView { command.frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 150)
                Text("Long request: scroll to read all of it before you allow it.").font(.caption).foregroundStyle(.secondary)
            } else {
                command
            }
            if let change = tab.change(for: request), !change.text.isEmpty {
                ScrollView {
                    Text(change.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                .frame(height: min(150, CGFloat(change.text.filter(\.isNewline).count + 2) * 15 + 12))
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Proposed text")
            }
            ViewThatFits(in: .horizontal) {
                HStack { options }
                VStack(alignment: .leading) { options }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.opacity(outsideSandbox ? 0.2 : 0.13), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tone.opacity(outsideSandbox ? 0.5 : 0.24)))
    }

    private var command: some View {
        Text(request.title).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(request.title)
    }

    @ViewBuilder
    private var options: some View {
        let firstAllow = request.options.first(where: { $0.kind.lowercased().contains("allow") })?.id
        let firstReject = request.options.first(where: { $0.kind.lowercased().contains("reject") || $0.kind.lowercased().contains("deny") })?.id
        ForEach(request.options, id: \.id) { option in
            if option.id == firstAllow {
                Button(option.name) { tab.answer(option) }
                    .buttonStyle(.borderedProminent)
            } else if option.id == firstReject {
                Button(option.name) { tab.answer(option) }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .keyboardShortcut(.cancelAction)
            } else {
                Button(option.name) { tab.answer(option) }
                    .buttonStyle(.bordered)
            }
        }
    }
}

/// Minimal local performance indicators; sampled only while the window exists.
struct StatusBar: View {
    let tab: ProjectTab?
    @ObservedObject var engine: Engine
    var activeModelName: String? = nil
    var switchingModelName: String? = nil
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
            Label("Memory: \(label)", systemImage: "memorychip").foregroundStyle(color)
                .help("Memory pressure: \(label). Available headroom: \(gib(headroom.availableBytes)) GiB. Swap used: \(gib(headroom.swapUsedBytes)) GiB.")
            if showMemoryDetails {
                Text("\(gib(headroom.availableBytes)) GiB free")
                    .foregroundStyle(.secondary)
                    .help("Live reclaimable memory headroom")
            }
            if let switchingModelName {
                Divider().frame(height: 12)
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Switching to \(switchingModelName)…").foregroundStyle(.orange)
                }
            } else if showMemoryDetails, let activeModelName, engine.state == .ready {
                Divider().frame(height: 12)
                Label(activeModelName, systemImage: "cpu")
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help("Model currently loaded in the inference engine")
            }
            Spacer(minLength: 8)
            if let tab { ContextIndicator(tab: tab).fixedSize(horizontal: true, vertical: false) }
            if engine.state == .ready, (performance?.prefill != nil || performance?.decode != nil) {
                Divider().frame(height: 12)
                if let prefill = performance?.prefill {
                    rate("Prefill", prefill)
                        .help("Uncached prompt tokens per second in the latest completed model call across all folders.")
                }
                if let decode = performance?.decode {
                    rate("Decode", decode)
                        .help("Generated tokens per second after the first token in the latest completed model call across all folders.")
                }
            }
        }
    }

    private func rate(_ label: String, _ value: Double) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text("\(value.formatted(.number.precision(.fractionLength(1)))) tok/s")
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
        let text = contextLabel(tab.context, choice: tab.contextChoice)
        let max = tab.context?.size
        Menu {
            Picker("Context window", selection: $tab.contextChoice) {
                Text("Auto").tag(ContextChoice.auto)
                ForEach(tab.contextChoices, id: \.self) { Text(Self.short($0)).tag(ContextChoice.tokens($0)) }
                Text("Maximum").tag(ContextChoice.maximum)
            }.pickerStyle(.inline)
        } label: {
            Label(text, systemImage: tab.context?.compacting == true ? "arrow.triangle.2.circlepath" : "text.alignleft")
        }
        .menuStyle(.borderlessButton)
        .foregroundStyle(tab.context?.compacting == true ? Color.orange : Color.secondary)
        .disabled(!tab.ready || tab.busy || tab.loadingConversation)
        .help("Tokens in this chat's context and the window the agent works within. Older messages are summarized when the window fills, so a smaller window summarizes earlier and keeps long chats fast. Auto uses the engine's limit and also summarizes early when it measures that the long context slowed the model down; Maximum uses only the engine's limit\(max.map { " (\(Self.short($0)))" } ?? ""). A new choice applies to your next message in this tab. “~” marks a count estimated after summarizing.")
        .accessibilityLabel(text)
    }
    static func short(_ n: UInt64) -> String { n >= 1_048_576 ? "\(n / 1_048_576)M tokens" : "\(n / 1024)K tokens" }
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
                if store.setup == .starting {
                    Text("The first start after a download or update can take a few minutes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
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
                    VStack(spacing: 3) {
                        Text("\(size(received)) of \(size(total))").monospacedDigit()
                        if let rate = store.downloadRateBytesPerSec, rate >= 1024 {
                            let speed = "\(size(Int64(rate)))/s"
                            let eta = DownloadProgress.etaText(remainingBytes: max(0, total - received), rateBytesPerSec: rate)
                            Text(eta.map { "\(speed) · \($0)" } ?? speed)
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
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
    var canInstall: Bool = true
    var canReplace: () -> Bool
    var replacing: (Bool) -> Void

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
                    Button("Update Now") { updater.install(release, canReplace: canReplace, replacing: replacing) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(!canInstall)
                        .help(canInstall ? "Download and install v\(release.version.string)" : "Wait for running tasks to finish before updating")
                    Button { updater.dismissed = true } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Dismiss").help("Dismiss")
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
                    Text("Update failed: \(message)").font(.callout).lineLimit(3).help(message)
                    Spacer()
                    Button("Retry") { updater.install(release, canReplace: canReplace, replacing: replacing) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(!canInstall)
                    Button { updater.dismissed = true } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Dismiss").help("Dismiss")
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.orange.opacity(0.10))
                Divider()
            }
        }
    }
}

/// Whether the transcript is at its end, and the one place that scrolls it.
/// Reads the enclosing NSScrollView directly: it stays exact while rows of
/// different heights are created lazily, and works on macOS 14.
@MainActor
final class ScrollState: ObservableObject {
    @Published private(set) var pinned = true
    private weak var scrollView: NSScrollView?
    private weak var observedDocument: NSView?
    private var observers: [NSObjectProtocol] = []
    private var documentObserver: NSObjectProtocol?
    private var dragging = false
    private var programmatic = false
    private static let slack: CGFloat = 24

    func attach(_ view: NSScrollView) {
        guard scrollView !== view else { return }
        detach()
        scrollView = view
        let clip = view.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ object: Any?, _ action: @escaping @MainActor (ScrollState) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        observe(NSView.boundsDidChangeNotification, clip) { $0.boundsChanged() }
        observe(NSView.frameDidChangeNotification, clip) { $0.contentChanged() }
        observe(NSScrollView.willStartLiveScrollNotification, view) { $0.dragging = true }
        observe(NSScrollView.didEndLiveScrollNotification, view) { $0.dragging = false; $0.boundsChanged() }
        observeDocument()
        if pinned { scrollToEnd() }
    }

    /// SwiftUI replaces the documentView when content changes; re-register only
    /// when it actually changed, so frame notifications keep driving `contentChanged`.
    private func observeDocument() {
        guard let document = scrollView?.documentView, document !== observedDocument else { return }
        if let documentObserver { NotificationCenter.default.removeObserver(documentObserver) }
        documentObserver = nil
        observedDocument = document
        document.postsFrameChangedNotifications = true
        documentObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.contentChanged() }
        }
    }

    private func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let documentObserver { NotificationCenter.default.removeObserver(documentObserver) }
        documentObserver = nil
        observedDocument = nil
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let documentObserver { NotificationCenter.default.removeObserver(documentObserver) }
    }

    /// Jump to the end and follow new content from now on.
    func pin() {
        setPinned(true)
        scrollToEnd()
    }

    /// Stop following (the reader opened details and wants to stay there).
    func release() { setPinned(false) }

    private func setPinned(_ value: Bool) { if pinned != value { pinned = value } }

    private func distanceFromEnd() -> CGFloat? {
        guard let view = scrollView, let document = view.documentView else { return nil }
        let clip = view.contentView.bounds
        return document.isFlipped ? document.bounds.maxY - clip.maxY : clip.minY - document.bounds.minY
    }

    private func boundsChanged() {
        guard !programmatic, let distance = distanceFromEnd() else { return }
        setPinned(distance <= Self.slack)
    }

    /// Content or window size changed: stay at the end if that is where the reader was.
    private func contentChanged() {
        observeDocument()
        if pinned && !dragging { scrollToEnd() }
    }

    private func scrollToEnd() {
        guard let view = scrollView, let document = view.documentView else { return }
        let clip = view.contentView
        let y = document.isFlipped ? max(document.bounds.maxY - clip.bounds.height, document.bounds.minY) : document.bounds.minY
        guard abs(clip.bounds.minY - y) > 0.5 else { return }
        programmatic = true
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        view.reflectScrolledClipView(clip)
        programmatic = false
    }
}

/// Invisible view inside the scroll content that hands its NSScrollView to the state.
struct ScrollAnchor: NSViewRepresentable {
    let state: ScrollState
    func makeNSView(context: Context) -> NSView { Anchor(state: state) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        let state: ScrollState
        init(state: ScrollState) { self.state = state; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let scrollView = self.enclosingScrollView else { return }
                MainActor.assumeIsolated { self.state.attach(scrollView) }
            }
        }
    }
}

/// Copies a whole reply as the Markdown the model wrote.
struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .help("Copy reply").accessibilityLabel("Copy reply")
    }
}

struct CopyCodeButton: View {
    let code: String
    let label: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Label(copied ? "Copied" : (label.isEmpty ? "Copy code" : "Copy \(label)"),
                  systemImage: copied ? "checkmark" : "curlybraces")
                .font(.caption)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .help("Copy code block")
    }
}

enum FolderDrop {
    static func handle(_ providers: [NSItemProvider], onFolder: @escaping @MainActor (URL) -> Void) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                var isDir: ObjCBool = false
                let target = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
                    ? url : url.deletingLastPathComponent()
                Task { @MainActor in onFolder(target) }
            }
        }
        return accepted
    }

    static func handleAnyFile(_ providers: [NSItemProvider], onURL: @escaping @MainActor (URL) -> Void) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in onURL(url) }
            }
        }
        return accepted
    }
}
