import XCTest
@testable import Mocal

final class JSONParserTests: XCTestCase {
    func testParsesNotificationLines() throws {
        let line = #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"hello\nworld"}}}}"#
        let obj = try XCTUnwrap(JSONParser.parse(line.data(using: .utf8)!) as? [String: Any])
        XCTAssertEqual(obj["method"] as? String, "session/update")
        let params = try XCTUnwrap(obj["params"] as? [String: Any])
        let update = try XCTUnwrap(params["update"] as? [String: Any])
        let content = try XCTUnwrap(update["content"] as? [String: Any])
        XCTAssertEqual(content["text"] as? String, "hello\nworld")
    }

    func testHandlesEscapesUnicodeAndNumbers() throws {
        let line = #"{"id":42,"n":3.5,"ok":true,"none":null,"arr":[1,"two"],"esc":"a\tb\"c\\d\u00e9\ud83d\ude00"}"#
        let obj = try XCTUnwrap(JSONParser.parse(line.data(using: .utf8)!) as? [String: Any])
        XCTAssertEqual(obj["id"] as? Int, 42)
        XCTAssertEqual(obj["n"] as? Double, 3.5)
        XCTAssertEqual(obj["ok"] as? Bool, true)
        XCTAssertNotNil(obj["none"])
        XCTAssertEqual((obj["arr"] as? [Any])?.count, 2)
        XCTAssertEqual(obj["esc"] as? String, "a\tb\"c\\dé😀")
    }

    func testRejectsMalformedInput() {
        XCTAssertNil(JSONParser.parse(Data()))
        XCTAssertNil(JSONParser.parse(#"{"unterminated": "abc"#.data(using: .utf8)!))
        XCTAssertNil(JSONParser.parse(#"{"bad": "\u12"}"#.data(using: .utf8)!))
        XCTAssertNil(JSONParser.parse(#"{"ok":1} trailing"#.data(using: .utf8)!))
    }

    func testSplitLinesAcrossChunks() {
        // Simulates the ACP stream arriving in arbitrary chunks.
        var scanPos = 0
        var buffer = Data()
        var lines: [String] = []
        func consume(_ chunk: String) {
            buffer.append(chunk.data(using: .utf8)!)
            var lineStart = 0
            while scanPos < buffer.count {
                if buffer[scanPos] == 0x0A {
                    if let line = String(data: buffer[lineStart..<scanPos], encoding: .utf8) { lines.append(line) }
                    lineStart = scanPos + 1
                }
                scanPos += 1
            }
            if lineStart > 0 {
                if lineStart == buffer.count {
                    buffer.removeAll(keepingCapacity: true)
                    scanPos = 0
                } else {
                    buffer = Data(buffer[lineStart...])
                    scanPos -= lineStart
                }
            }
        }
        consume(#"{"jsonrpc":"2.0","#)
        consume(#""method":"session/update"}"#)
        consume("\n{\"a\":1}\n{\"b\":")
        consume("2}\n")
        XCTAssertEqual(lines, [#"{"jsonrpc":"2.0","method":"session/update"}"#, #"{"a":1}"#, #"{"b":2}"#])
    }

    func testChatRowFoldingAndContentVersionBump() async {
        await MainActor.run {
            let folder = URL(fileURLWithPath: "/tmp/mocal-test")
            let tab = ProjectTab(folder: folder, settings: { fatalError("not used") })
            tab.items = [.init(kind: .thought, text: "a"), .init(kind: .tool(.init(id: "t", title: "T", status: "running"))),
                         .init(kind: .assistant, text: "hi")]
            XCTAssertEqual(tab.rows.count, 2, "tool/thought runs fold into one row")
            let before = tab.contentVersion
            tab.items[2].text += "!"
            tab.invalidate()
            XCTAssertGreaterThan(tab.contentVersion, before, "streamed text must bump the version")
        }
    }
}
