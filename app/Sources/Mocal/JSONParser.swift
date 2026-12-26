import Foundation

/// Minimal recursive-descent JSON parser for ACP notification lines.
/// Parses UTF-8 bytes without copying substrings; only dictionaries, arrays and
/// primitives are needed for the agent's newline-delimited protocol stream.
/// Malformed input returns `nil` (the caller skips the line, as before).
enum JSONParser {
    static func parse(_ data: Data) -> Any? {
        var parser = Parser(data: data)
        do {
            let v = try parser.value()
            parser.skipWhitespace()
            guard parser.pos == parser.bytes.count else { return nil }
            return v
        } catch { return nil }
    }

    struct Parser {
        let bytes: [UInt8]
        var pos = 0
        var depth = 0
        private static let maxDepth = 128

        init(data: Data) {
            // One contiguous copy keeps the hot loop fast; per-byte Data indexing
            // would be slower than scanning a plain buffer.
            var bytes = [UInt8]()
            bytes.reserveCapacity(data.count)
            data.withUnsafeBytes { bytes.append(contentsOf: $0.bindMemory(to: UInt8.self)) }
            self.bytes = bytes
        }

        mutating func value() throws -> Any {
            skipWhitespace()
            guard pos < bytes.count else { throw failure() }
            switch bytes[pos] {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return try string()
            case UInt8(ascii: "t"):
                guard match("true") else { throw failure() }
                pos += 4; return true
            case UInt8(ascii: "f"):
                guard match("false") else { throw failure() }
                pos += 5; return false
            case UInt8(ascii: "n"):
                guard match("null") else { throw failure() }
                pos += 4; return NSNull()
            default: return try number()
            }
        }

        private mutating func object() throws -> [String: Any] {
            depth += 1
            guard depth <= Self.maxDepth else { throw failure() }
            defer { depth -= 1 }
            pos += 1                                  // consume '{'
            var result: [String: Any] = [:]
            skipWhitespace()
            if pos < bytes.count && bytes[pos] == UInt8(ascii: "}") { pos += 1; return result }
            while true {
                skipWhitespace()
                guard pos < bytes.count, bytes[pos] == UInt8(ascii: "\"") else { throw failure() }
                let key = try string()
                skipWhitespace()
                guard pos < bytes.count, bytes[pos] == UInt8(ascii: ":") else { throw failure() }
                pos += 1
                result[key] = try value()
                skipWhitespace()
                guard pos < bytes.count else { throw failure() }
                if bytes[pos] == UInt8(ascii: ",") { pos += 1; continue }
                if bytes[pos] == UInt8(ascii: "}") { pos += 1; return result }
                throw failure()
            }
        }

        private mutating func array() throws -> [Any] {
            depth += 1
            guard depth <= Self.maxDepth else { throw failure() }
            defer { depth -= 1 }
            pos += 1                                  // consume '['
            var result: [Any] = []
            skipWhitespace()
            if pos < bytes.count && bytes[pos] == UInt8(ascii: "]") { pos += 1; return result }
            while true {
                result.append(try value())
                skipWhitespace()
                guard pos < bytes.count else { throw failure() }
                if bytes[pos] == UInt8(ascii: ",") { pos += 1; continue }
                if bytes[pos] == UInt8(ascii: "]") { pos += 1; return result }
                throw failure()
            }
        }

        private mutating func string() throws -> String {
            pos += 1                                  // consume opening quote
            let start = pos
            var result = ""
            var segmentStart = start
            var sawEscape = false
            while pos < bytes.count {
                let b = bytes[pos]
                if b == UInt8(ascii: "\"") {       // closing quote
                    let end = pos
                    pos += 1
                    if !sawEscape {
                        return String(decoding: bytes[start..<end], as: UTF8.self)
                    }
                    result += String(decoding: bytes[segmentStart..<end], as: UTF8.self)
                    return result
                }
                if b == UInt8(ascii: "\\") {       // escape sequence
                    sawEscape = true
                    result += String(decoding: bytes[segmentStart..<pos], as: UTF8.self)
                    pos += 1
                    guard pos < bytes.count else { throw failure() }
                    switch bytes[pos] {
                    case UInt8(ascii: "\""): result.append("\""); pos += 1
                    case UInt8(ascii: "\\"): result.append("\\"); pos += 1
                    case UInt8(ascii: "/"): result.append("/"); pos += 1
                    case UInt8(ascii: "b"): result.append("\u{0008}"); pos += 1
                    case UInt8(ascii: "f"): result.append("\u{000C}"); pos += 1
                    case UInt8(ascii: "n"): result.append("\n"); pos += 1
                    case UInt8(ascii: "r"): result.append("\r"); pos += 1
                    case UInt8(ascii: "t"): result.append("\t"); pos += 1
                    case UInt8(ascii: "u"):
                        pos += 1
                        guard pos + 4 <= bytes.count else { throw failure() }
                        let hex = String(decoding: bytes[pos..<pos + 4], as: UTF8.self)
                        guard isHex4(bytes[pos..<pos + 4]), let unit = UInt32(hex, radix: 16) else { throw failure() }
                        pos += 4
                        if unit >= 0xD800 && unit <= 0xDBFF {
                            if pos + 6 <= bytes.count,
                               bytes[pos] == UInt8(ascii: "\\"), bytes[pos + 1] == UInt8(ascii: "u"),
                               isHex4(bytes[pos + 2..<pos + 6]),
                               let low = UInt32(String(decoding: bytes[pos + 2..<pos + 6], as: UTF8.self), radix: 16),
                               low >= 0xDC00 && low <= 0xDFFF {
                                let scaled = 0x10000 + (unit - 0xD800) * 0x400 + (low - 0xDC00)
                                pos += 6
                                guard let unicodeScalar = UnicodeScalar(scaled) else { throw failure() }
                                result.append(Character(unicodeScalar))
                            } else {
                                result.append("\u{FFFD}")
                            }
                        } else if unit >= 0xDC00 && unit <= 0xDFFF {
                            result.append("\u{FFFD}")
                        } else {
                            guard let unicodeScalar = UnicodeScalar(unit) else { throw failure() }
                            result.append(Character(unicodeScalar))
                        }
                    default: throw failure()
                    }
                    segmentStart = pos
                    continue
                }
                pos += 1
            }
            throw failure()
        }

        private func isHex4(_ slice: ArraySlice<UInt8>) -> Bool {
            slice.allSatisfy {
                ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) ||
                ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f")) ||
                ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "F"))
            }
        }

        private mutating func number() throws -> Any {
            let start = pos
            if pos < bytes.count && bytes[pos] == UInt8(ascii: "-") { pos += 1 }
            var digits = 0
            var isFloat = false
            while pos < bytes.count {
                let b = bytes[pos]
                if b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") { digits += 1; pos += 1 }
                else if b == UInt8(ascii: ".") || b == UInt8(ascii: "e") || b == UInt8(ascii: "E") ||
                        b == UInt8(ascii: "+") || b == UInt8(ascii: "-") { isFloat = true; pos += 1 }
                else { break }
            }
            guard digits > 0 else { throw failure() }
            let text = String(decoding: bytes[start..<pos], as: UTF8.self)
            if !isFloat {
                if let n = Int(text) { return n }
            }
            if let d = Double(text), d.isFinite { return d }
            throw failure()
        }

        mutating func skipWhitespace() {
            while pos < bytes.count {
                switch bytes[pos] {
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"): pos += 1
                default: return
                }
            }
        }

        private mutating func match(_ literal: String) -> Bool {
            let lit = [UInt8](literal.utf8)
            guard pos + lit.count <= bytes.count else { return false }
            for (i, b) in lit.enumerated() where bytes[pos + i] != b { return false }
            return true
        }

        private func failure() -> Error {
            struct JSONError: Error {}
            return JSONError()
        }
    }
}
