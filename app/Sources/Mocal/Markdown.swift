import SwiftUI
import AppKit

/// Small Markdown renderer for assistant replies. Foundation parses; nothing is
/// executed or fetched: raw HTML stays plain text, images show only their
/// description, and only http(s) and mailto links stay clickable.
struct MDBlock: Identifiable {
    enum Kind: Equatable {
        case paragraph
        case heading(Int)
        case code(String)
        case item(marker: String, depth: Int)
        case quote(depth: Int)
        case rule
        case table
    }
    let id: Int
    var kind: Kind
    var text = AttributedString()
    var rows: [[AttributedString]] = []      // tables: first row is the header
}

enum Markdown {
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 200; return c }()
    private final class Box { let blocks: [MDBlock]; init(_ b: [MDBlock]) { blocks = b } }

    static func blocks(_ source: String) -> [MDBlock] {
        if let hit = cache.object(forKey: source as NSString) { return hit.blocks }
        let blocks = parse(source)
        cache.setObject(Box(blocks), forKey: source as NSString)
        return blocks
    }

    static func parse(_ source: String) -> [MDBlock] {
        guard var text = try? AttributedString(markdown: source, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible))
        else { return [MDBlock(id: 0, kind: .paragraph, text: AttributedString(source))] }
        sanitize(&text)

        var blocks: [MDBlock] = []
        var seenItems = Set<Int>()
        var currentKey: Int?
        func append(_ kind: MDBlock.Kind, key: Int, _ piece: AttributedString) {
            if currentKey == key, !blocks.isEmpty { blocks[blocks.count - 1].text += piece; return }
            blocks.append(MDBlock(id: blocks.count, kind: kind, text: piece))
            currentKey = key
        }
        var tableID: Int?, rowID: Int?
        for run in text.runs {
            let piece = AttributedString(text[run.range])
            let comps = run.presentationIntent?.components ?? []
            guard let inner = comps.first else { append(.paragraph, key: -1, piece); continue }
            if case .tableCell = inner.kind, let table = comps.last, comps.count >= 3 {
                let row = comps[1].identity
                if tableID != table.identity {
                    blocks.append(MDBlock(id: blocks.count, kind: .table)); tableID = table.identity; rowID = nil
                }
                if rowID != row { blocks[blocks.count - 1].rows.append([]); rowID = row }
                blocks[blocks.count - 1].rows[blocks[blocks.count - 1].rows.count - 1].append(piece)
                currentKey = -2
                continue
            }
            tableID = nil
            let depth = comps.filter { if case .orderedList = $0.kind { true } else if case .unorderedList = $0.kind { true } else { false } }.count
            let quote = comps.filter { if case .blockQuote = $0.kind { true } else { false } }.count
            switch inner.kind {
            case .header(let level): append(.heading(level), key: inner.identity, piece)
            case .codeBlock(let lang): append(.code(lang ?? ""), key: inner.identity, piece)
            case .thematicBreak: blocks.append(MDBlock(id: blocks.count, kind: .rule)); currentKey = nil
            default:
                if let i = comps.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
                   case .listItem(let ordinal) = comps[i].kind {
                    var marker = ""
                    if seenItems.insert(comps[i].identity).inserted {
                        marker = (i + 1 < comps.count && { if case .orderedList = comps[i + 1].kind { true } else { false } }())
                            ? "\(ordinal)." : "•"
                    }
                    append(.item(marker: marker, depth: max(depth, 1)), key: inner.identity, piece)
                } else if quote > 0 {
                    append(.quote(depth: quote), key: inner.identity, piece)
                } else {
                    append(.paragraph, key: inner.identity, piece)
                }
            }
        }
        for i in blocks.indices {                 // a fenced block ends with its own newline
            if case .code = blocks[i].kind, blocks[i].text.characters.last == "\n" { blocks[i].text.characters.removeLast() }
        }
        return blocks
    }

    /// No images, no scripts-by-link: model output is untrusted.
    static func sanitize(_ text: inout AttributedString) {
        for run in text.runs {
            if run.imageURL != nil { text[run.range].imageURL = nil }
            if let url = run.link, !["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                text[run.range].link = nil
            }
        }
    }
}

struct MarkdownView: View {
    let source: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Markdown.blocks(source)) { BlockView(block: $0) }
        }
        .lineSpacing(2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockView: View {
    let block: MDBlock
    var body: some View {
        switch block.kind {
        case .paragraph:
            Text(block.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .heading(let level):
            Text(block.text).font(headingFont(level)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        case .item(let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).frame(minWidth: 16, alignment: .trailing).foregroundStyle(.secondary)
                Text(block.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, CGFloat(depth - 1) * 20)
        case .quote:
            HStack(spacing: 8) {
                Rectangle().fill(.quaternary).frame(width: 3)
                Text(block.text).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        case .rule:
            Divider()
        case .code(let language):
            CodeBlock(language: language, code: String(block.text.characters))
        case .table:
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                ForEach(Array(block.rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell).fontWeight(index == 0 ? .semibold : .regular).textSelection(.enabled)
                        }
                    }
                    if index == 0 { Divider().gridCellUnsizedAxes(.horizontal).gridCellColumns(max(row.count, 1)) }
                }
            }
            .padding(8).background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
        }
    }
    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline
        default: .subheadline.bold()
        }
    }
}

/// Monospaced code, scrolls sideways instead of wrapping, with a copy button.
struct CodeBlock: View {
    let language: String
    let code: String
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Copy code")
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
            ScrollView(.horizontal) {
                Text(code).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true).padding(10)
            }
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }
}
