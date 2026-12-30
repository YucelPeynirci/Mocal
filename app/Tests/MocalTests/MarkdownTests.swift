import XCTest
@testable import Mocal

final class MarkdownTests: XCTestCase {
    private func plain(_ b: MDBlock) -> String { String(b.text.characters) }

    func testBlocksHeadingsListsAndCode() {
        let b = Markdown.parse("# Title\n\nHello **bold** and `x`.\n\n1. one\n2. two\n   - nested\n\n```swift\nlet a = 1\n```\n\n---\n\n> quote")
        XCTAssertEqual(b[0].kind, .heading(1)); XCTAssertEqual(plain(b[0]), "Title")
        XCTAssertEqual(b[1].kind, .paragraph); XCTAssertEqual(plain(b[1]), "Hello bold and x.")
        XCTAssertEqual(b[2].kind, .item(marker: "1.", depth: 1))
        XCTAssertEqual(b[3].kind, .item(marker: "2.", depth: 1))
        XCTAssertEqual(b[4].kind, .item(marker: "•", depth: 2)); XCTAssertEqual(plain(b[4]), "nested")
        XCTAssertEqual(b[5].kind, .code("swift")); XCTAssertEqual(plain(b[5]), "let a = 1", "fence newline trimmed")
        XCTAssertEqual(b[6].kind, .rule)
        XCTAssertEqual(b[7].kind, .quote(depth: 1))
        XCTAssertTrue(b[1].text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(b[1].text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    func testTable() {
        let b = Markdown.parse("| a | b |\n|---|---|\n| 1 | 2 |")
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].rows.map { $0.map { String($0.characters) } }, [["a", "b"], ["1", "2"]])
    }

    func testEmptyTableCellsAndRows() {
        let source = "|  | b |  |\n|---|---|---|\n| | | |\n| 1 | | 3 |\n| | x | |\n| | | |"
        let rows = Markdown.parse(source).first?.rows.map { $0.map { String($0.characters) } }
        XCTAssertEqual(rows, [["", "b", ""], ["", "", ""], ["1", "", "3"], ["", "x", ""], ["", "", ""]])
        XCTAssertEqual(Markdown.attributed(source).string, "\tb\t\n\t\t\n1\t\t3\n\tx\t\n\t\t")
        XCTAssertEqual(Markdown.parse("| | |\n|---|---|\n| | |").first?.rows.count, 2)
        XCTAssertEqual(Markdown.parse("| | |\n|---|---|\n|1|2|").first?.rows.count, 2)
    }

    func testEmptyRowSyntaxOutsideTablesIsPreserved() {
        XCTAssertEqual(plain(Markdown.parse("```\n| | |\n```")[0]), "| | |")
        XCTAssertEqual(plain(Markdown.parse("| | |")[0]), "| | |")
        XCTAssertEqual(plain(Markdown.parse("\u{e000}")[0]), "\u{e000}")
    }

    func testHalfWrittenMarkupStaysStableWhileStreaming() {
        let full = "Intro **bold text** then `code` and\n\n```py\nprint(1)\nprint(2)\n```\n\n- a\n- b"
        for n in 0...full.count {                                  // every prefix of the stream parses
            let b = Markdown.parse(String(full.prefix(n)))
            XCTAssertLessThanOrEqual(b.count, 8)
        }
        let open = Markdown.parse("```py\nprint(1)")                // unclosed fence is already a code block
        XCTAssertEqual(open.first?.kind, .code("py"))
        XCTAssertEqual(plain(open[0]), "print(1)")
        XCTAssertTrue(plain(Markdown.parse("a **unclosed")[0]).contains("**unclosed"), "no markup is lost or half-applied")
    }

    func testModelOutputIsNotExecutedOrFetched() {
        let b = Markdown.parse("Look ![pic](https://evil.example/x.png) [bad](javascript:alert(1)) [file](file:///etc/passwd) [ok](https://example.com)\n\n<script>alert(1)</script>\n\n<img src=x onerror=alert(1)>")
        let all = b.flatMap { $0.text.runs }
        XCTAssertTrue(all.allSatisfy { $0.imageURL == nil }, "images are never loaded")
        let links = all.compactMap { $0.link?.absoluteString }
        XCTAssertEqual(links, ["https://example.com"], "only http(s)/mailto links stay clickable")
        XCTAssertTrue(b.map(plain).joined().contains("<script>alert(1)</script>"), "HTML is shown as text")
    }

    func testLongContentWithoutBreaksDoesNotCrash() {
        let long = String(repeating: "x", count: 200_000)
        XCTAssertEqual(Markdown.parse(long).count, 1)
        XCTAssertEqual(Markdown.parse("").count, 0)
    }
}

final class MarkdownRenderTests: XCTestCase {
    func testOneStringHoldsEveryBlockSoSelectionCanSpanThem() {
        let s = Markdown.attributed("# Title\n\nHello **bold** `x`.\n\n- one\n- two\n\n```\nlet a = 1\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n[ok](https://example.com)")
        XCTAssertEqual(s.string, "Title\nHello bold x.\n•\tone\n•\ttwo\nlet a = 1\na\tb\n1\t2\nok")
        let link = s.attribute(.link, at: s.length - 1, effectiveRange: nil) as? URL
        XCTAssertEqual(link?.absoluteString, "https://example.com")
        let bold = s.attribute(.font, at: 12, effectiveRange: nil) as? NSFont
        XCTAssertTrue(bold?.fontDescriptor.symbolicTraits.contains(.bold) ?? false)
    }
    @MainActor
    func testGrowingReplyLooksTheSameAsOneShownAtOnce() {
        func view() -> WrappingTextView {
            let v = WrappingTextView(usingTextLayoutManager: false)
            v.textContainer?.widthTracksTextView = false
            return v
        }
        let full = "Title 👩‍💻\n===\n\nHello **bold 日本** `x`.\n\n- one\n- two\n  - three\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\n| a | b |\n|---|---|\n| 1 | long cell |\n\n> quote 🎉\n\n[ok](https://example.com) end"
        let growing = view(), replaced = view()   // `replaced` gets the whole text every time
        for text in (0...full.count).map({ String(full.prefix($0)) }) + [String(full.prefix(40)), "other", "", full] {
            let rendered = Markdown.attributed(text, live: true)
            XCTAssertEqual(rendered, Markdown.attributed(text), "live and finished replies render alike")
            growing.show(rendered)
            replaced.textStorage?.setAttributedString(rendered)
            XCTAssertEqual(growing.height(for: 300), replaced.height(for: 300), text)
            XCTAssertEqual(growing.textStorage, replaced.textStorage, text)
        }
    }
    func testEmptyReplyIsEmpty() { XCTAssertEqual(Markdown.attributed("").length, 0) }
}
