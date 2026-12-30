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
        // Foundation emits no runs for a completely empty row, including a
        // final row with no following row index. Give pipe-only lines one run.
        let marker = source.contains("\u{e000}") ? UUID().uuidString : "\u{e000}"
        let input = source.contains("|") ? source.replacingOccurrences(
            of: #"(?m)^([ \t]*\|)(?=[ \t|]*\|[ \t]*\r?$)"#,
            with: "$1" + marker, options: .regularExpression) : source
        guard var text = try? AttributedString(markdown: input, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible))
        else { return [MDBlock(id: 0, kind: .paragraph, text: AttributedString(source))] }
        sanitize(&text)
        let marked = input != source

        var blocks: [MDBlock] = []
        var seenItems = Set<Int>()
        var currentKey: Int?
        func append(_ kind: MDBlock.Kind, key: Int, _ piece: AttributedString) {
            if currentKey == key, !blocks.isEmpty { blocks[blocks.count - 1].text += piece; return }
            blocks.append(MDBlock(id: blocks.count, kind: kind, text: piece))
            currentKey = key
        }
        var tableID: Int?
        for run in text.runs {
            var piece = AttributedString(text[run.range])
            if marked {
                let plain = String(piece.characters).replacingOccurrences(of: marker, with: "")
                piece = AttributedString(plain, attributes: run.attributes)
            }
            let comps = run.presentationIntent?.components ?? []
            guard let inner = comps.first else { append(.paragraph, key: -1, piece); continue }
            if case .tableCell(let column) = inner.kind, comps.count >= 3,
               case .table(let columns) = comps[2].kind, columns.indices.contains(column) {
                let table = comps[2].identity
                if tableID != table {
                    blocks.append(MDBlock(id: blocks.count, kind: .table))
                    tableID = table
                }
                let row: Int
                switch comps[1].kind {
                case .tableHeaderRow: row = 0
                case .tableRow(let index): row = index
                default: continue
                }
                let block = blocks.count - 1
                while blocks[block].rows.count <= row {
                    blocks[block].rows.append(Array(repeating: AttributedString(), count: columns.count))
                }
                blocks[block].rows[row][column] += piece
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

    /// No images, no scripts-by-link: model output is untrusted. Ranges are
    /// collected first so the mutation never happens while iterating the runs.
    static func sanitize(_ text: inout AttributedString) {
        var images: [Range<AttributedString.Index>] = []
        var links: [Range<AttributedString.Index>] = []
        for run in text.runs {
            if run.imageURL != nil { images.append(run.range) }
            if let url = run.link, !["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                links.append(run.range)
            }
        }
        for range in images { text[range].imageURL = nil }
        for range in links { text[range].link = nil }
    }
}

extension Markdown {
    private static let attributedCache: NSCache<NSString, NSAttributedString> = { let c = NSCache<NSString, NSAttributedString>(); c.countLimit = 200; return c }()

    /// The whole reply as one attributed string, so a single text view can select and copy
    /// across paragraphs, lists, code and tables.
    /// A reply still being written changes many times a second; those versions are not kept.
    static func attributed(_ source: String, live: Bool = false) -> NSAttributedString {
        if live { return render(parse(source)) }
        if let hit = attributedCache.object(forKey: source as NSString) { return hit }
        let result = render(blocks(source))
        attributedCache.setObject(result, forKey: source as NSString)
        return result
    }

    private static let bodySize: CGFloat = 13

    static func render(_ blocks: [MDBlock]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: bodySize)
        for (index, block) in blocks.enumerated() {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2
            style.paragraphSpacing = 8
            let piece = NSMutableAttributedString()
            if index > 0, case .code = blocks[index - 1].kind { style.paragraphSpacingBefore = 8 }   // code lines carry no spacing of their own
            switch block.kind {
            case .paragraph:
                piece.append(inline(block.text, font: body))
            case .heading(let level):
                let size: CGFloat = [1: 18, 2: 16, 3: 14][level] ?? 13
                piece.append(inline(block.text, font: .boldSystemFont(ofSize: size)))
                style.paragraphSpacingBefore = index == 0 ? 0 : 6
            case .item(let marker, let depth):
                let indent = CGFloat(depth - 1) * 20
                style.firstLineHeadIndent = marker.isEmpty ? indent + 18 : indent
                style.headIndent = indent + 18
                style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 18)]
                style.paragraphSpacing = 3
                if !marker.isEmpty { piece.append(NSAttributedString(string: marker + "\t", attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor])) }
                piece.append(inline(block.text, font: body))
            case .quote(let depth):
                style.firstLineHeadIndent = CGFloat(depth) * 14
                style.headIndent = CGFloat(depth) * 14
                piece.append(inline(block.text, font: body))
                piece.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: piece.length))
            case .rule:
                piece.append(NSAttributedString(string: String(repeating: "\u{2500}", count: 24),
                                                attributes: [.font: body, .foregroundColor: NSColor.tertiaryLabelColor]))
            case .code:
                let mono = NSFont.monospacedSystemFont(ofSize: bodySize - 1, weight: .regular)
                piece.append(NSAttributedString(string: String(block.text.characters), attributes: [
                    .font: mono, .foregroundColor: NSColor.labelColor, .backgroundColor: NSColor.labelColor.withAlphaComponent(0.07)]))
                style.lineSpacing = 1
                style.paragraphSpacing = 0
                style.paragraphSpacingBefore = 6
            case .table:
                let columns = block.rows.map(\.count).max() ?? 0
                var widths = [CGFloat](repeating: 0, count: columns)
                let cells: [[NSAttributedString]] = block.rows.enumerated().map { r, row in
                    row.map { inline($0, font: r == 0 ? .boldSystemFont(ofSize: bodySize) : body) }
                }
                for row in cells {
                    for (c, cell) in row.enumerated() {
                        widths[c] = max(widths[c], cell.size().width)
                    }
                }
                var location: CGFloat = 0
                style.tabStops = widths.dropLast().map { width in location += width + 24; return NSTextTab(textAlignment: .left, location: location) }
                style.paragraphSpacing = 2
                for (r, row) in cells.enumerated() {
                    for (c, cell) in row.enumerated() {
                        if c > 0 { piece.append(NSAttributedString(string: "\t", attributes: [.font: body])) }
                        piece.append(cell)
                    }
                    if r < block.rows.count - 1 { piece.append(NSAttributedString(string: "\n", attributes: [.font: body])) }
                }
            }
            piece.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: piece.length))
            out.append(piece)
            if index < blocks.count - 1 { out.append(NSAttributedString(string: "\n", attributes: [.font: body, .paragraphStyle: style])) }
        }
        return out
    }

    private static func inline(_ text: AttributedString, font: NSFont) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            var f = font
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) { f = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular) }
            if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: NSColor.labelColor]
            if intent.contains(.code) { attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.07) }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return out
    }
}

/// Read-only text that wraps to the width it is given and selects freely across everything in it.
struct SelectableText: NSViewRepresentable {
    let text: NSAttributedString

    func makeNSView(context: Context) -> WrappingTextView {
        let view = WrappingTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        // The container is sized explicitly (sizeThatFits/height(for:)); tracking the
        // text view would clip content while LazyVStack recycles rows mid-stream.
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.heightTracksTextView = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: WrappingTextView, context: Context) {
        view.show(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WrappingTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 600
        return CGSize(width: width, height: nsView.height(for: width))
    }
}

final class WrappingTextView: NSTextView {
    /// The text as given; the storage itself may substitute fonts.
    private var shown = NSAttributedString()

    /// Replaces only the paragraphs from the first difference on, so a growing reply
    /// does not lay out everything above it again.
    func show(_ text: NSAttributedString) {
        guard let storage = textStorage else { return }
        let same = Self.commonPrefix(shown, text)
        guard same < shown.length || same < text.length else { return }
        let start = (text.string as NSString).paragraphRange(for: NSRange(location: same, length: 0)).location
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start),
                                  with: text.attributedSubstring(from: NSRange(location: start, length: text.length - start)))
        shown = text
        invalidateIntrinsicContentSize()
    }

    /// UTF-16 length of the shared beginning with equal characters and attributes.
    private static func commonPrefix(_ a: NSAttributedString, _ b: NSAttributedString) -> Int {
        let limit = min(a.length, b.length)
        let x = a.string as NSString, y = b.string as NSString
        var i = 0
        while i < limit {
            var ra = NSRange(), rb = NSRange()
            guard (a.attributes(at: i, effectiveRange: &ra) as NSDictionary)
                .isEqual(to: b.attributes(at: i, effectiveRange: &rb)) else { return i }
            let end = min(NSMaxRange(ra), NSMaxRange(rb), limit)
            let run = NSRange(location: i, length: end - i)
            if x.substring(with: run) != y.substring(with: run) {
                while i < end, x.character(at: i) == y.character(at: i) { i += 1 }
                return i
            }
            i = end
        }
        return limit
    }

    func height(for width: CGFloat) -> CGFloat {
        guard let container = textContainer, let layout = layoutManager else { return 0 }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height)
    }
    // The first click in an inactive window starts a selection instead of only focusing it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Scrolling belongs to the chat; a plain wheel or trackpad swipe over the text goes there.
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}
