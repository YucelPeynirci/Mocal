import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if store.setup == .ready || store.setup == .external { workspace } else { SetupView() }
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
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(tab.items) { ItemView(item: $0).id($0.id) }
                    }.padding()
                }
                .onChange(of: tab.items.last?.text) { _, _ in
                    if let last = tab.items.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            if let request = tab.permission { PermissionBar(tab: tab, request: request) }
            HStack {
                TextField("Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                    .onSubmit(submit).disabled(!tab.ready)
                if tab.busy { Button("Stop") { tab.stop() }.keyboardShortcut(".") }
                else { Button("Send", action: submit).disabled(!tab.ready || draft.isEmpty) }
            }.padding(8)
        }
        .task(id: store.setup) {
            await tab.start()
        }
    }
    private func submit() { tab.send(draft); draft = "" }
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
            Text(item.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        case .thought:
            Text(item.text).font(.callout).italic().foregroundStyle(.secondary).lineLimit(3)
        case .tool(let a):
            DisclosureGroup {
                Text(a.output.isEmpty ? "—" : a.output).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("\(a.title) · \(a.status)", systemImage: a.status == "completed" ? "checkmark.circle" : a.status == "failed" ? "xmark.octagon" : "gearshape")
                    .font(.callout)
            }
        case .notice:
            Text(item.text).font(.callout).foregroundStyle(.orange)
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
                Text("SimpleMacAI runs entirely on your Mac. It needs a one-time download of \(size(total)) (\(size(remaining)) still to go). Free disk space: \(size(free)).")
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
