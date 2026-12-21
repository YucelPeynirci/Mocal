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
    func testEmptyReplyIsEmpty() { XCTAssertEqual(Markdown.attributed("").length, 0) }
}
