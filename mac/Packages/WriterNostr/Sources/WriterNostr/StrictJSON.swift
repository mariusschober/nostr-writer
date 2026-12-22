import Foundation

/// JSON as it arrives from a relay, before anything in it is trusted.
///
/// Foundation's decoder silently keeps one of two duplicate object keys, so two
/// clients can read different events from the same bytes. This parser refuses
/// duplicates, bounds depth and item counts, and keeps strings byte-exact.
enum JSONValue: Sendable {
    case object([(key: String, value: JSONValue)])
    case array([JSONValue])
    case string(String)
    case integer(Int64)
    case otherNumber
    case bool(Bool)
    case null

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var integer: Int64? { if case .integer(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }

    subscript(key: String) -> JSONValue? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key.utf8.elementsEqual(key.utf8) }?.value
    }
}

public struct StrictJSONError: Error, Equatable, Sendable {
    public let reason: String
    public let byteOffset: Int
}

struct StrictJSONLimits: Sendable {
    var bytes = 2 << 20
    var depth = 16
    var items = 100_000
}

struct StrictJSONParser {
    private let bytes: [UInt8]
    private let limits: StrictJSONLimits
    private var index = 0
    private var items = 0

    static func parse(_ data: some Sequence<UInt8>, limits: StrictJSONLimits = .init()) throws -> JSONValue {
        let bytes = Array(data)
        guard bytes.count <= limits.bytes else { throw StrictJSONError(reason: "too large", byteOffset: limits.bytes) }
        guard String(exactUTF8: bytes) != nil else { throw StrictJSONError(reason: "invalid UTF-8", byteOffset: 0) }
        var parser = StrictJSONParser(bytes: bytes, limits: limits)
        let value = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.index == bytes.count else { throw parser.failure("trailing data") }
        return value
    }

    private init(bytes: [UInt8], limits: StrictJSONLimits) { self.bytes = bytes; self.limits = limits }

    private func failure(_ reason: String) -> StrictJSONError { .init(reason: reason, byteOffset: index) }

    private mutating func skipSpace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }

    private mutating func value(depth: Int) throws -> JSONValue {
        guard depth <= limits.depth else { throw failure("nested too deeply") }
        items += 1
        guard items <= limits.items else { throw failure("too many items") }
        skipSpace()
        guard index < bytes.count else { throw failure("unexpected end") }
        switch bytes[index] {
        case UInt8(ascii: "{"): return try object(depth: depth)
        case UInt8(ascii: "["): return try array(depth: depth)
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): try literal("true"); return .bool(true)
        case UInt8(ascii: "f"): try literal("false"); return .bool(false)
        case UInt8(ascii: "n"): try literal("null"); return .null
        default: return try number()
        }
    }

    private mutating func literal(_ text: StaticString) throws {
        let expected = text.withUTF8Buffer { Array($0) }
        guard bytes[index...].starts(with: expected) else { throw failure("unknown literal") }
        index += expected.count
    }

    private mutating func object(depth: Int) throws -> JSONValue {
        index += 1
        var members: [(key: String, value: JSONValue)] = []
        var seen: Set<[UInt8]> = []
        skipSpace()
        if take(UInt8(ascii: "}")) { return .object([]) }
        while true {
            skipSpace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw failure("expected a key") }
            let key = try string()
            guard seen.insert(Array(key.utf8)).inserted else { throw failure("duplicate key") }
            skipSpace()
            guard take(UInt8(ascii: ":")) else { throw failure("expected a colon") }
            members.append((key, try value(depth: depth + 1)))
            skipSpace()
            if take(UInt8(ascii: ",")) { continue }
            guard take(UInt8(ascii: "}")) else { throw failure("expected , or }") }
            return .object(members)
        }
    }

    private mutating func array(depth: Int) throws -> JSONValue {
        index += 1
        var values: [JSONValue] = []
        skipSpace()
        if take(UInt8(ascii: "]")) { return .array([]) }
        while true {
            values.append(try value(depth: depth + 1))
            skipSpace()
            if take(UInt8(ascii: ",")) { continue }
            guard take(UInt8(ascii: "]")) else { throw failure("expected , or ]") }
            return .array(values)
        }
    }

    private mutating func number() throws -> JSONValue {
        let start = index
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        _ = take(UInt8(ascii: "-"))
        let first = index
        while index < bytes.count, digits.contains(bytes[index]) { index += 1 }
        guard index > first else { throw failure("unexpected character") }
        guard bytes[first] != UInt8(ascii: "0") || index == first + 1 else { throw failure("leading zero") }
        var isInteger = true
        if take(UInt8(ascii: ".")) {
            isInteger = false
            let fraction = index
            while index < bytes.count, digits.contains(bytes[index]) { index += 1 }
            guard index > fraction else { throw failure("invalid number") }
        }
        if take(UInt8(ascii: "e")) || take(UInt8(ascii: "E")) {
            isInteger = false
            if !take(UInt8(ascii: "+")) { _ = take(UInt8(ascii: "-")) }
            let exponent = index
            while index < bytes.count, digits.contains(bytes[index]) { index += 1 }
            guard index > exponent else { throw failure("invalid number") }
        }
        guard isInteger, let value = Int64(String(decoding: bytes[start..<index], as: UTF8.self)) else { return .otherNumber }
        return .integer(value)
    }

    private mutating func string() throws -> String {
        index += 1
        var output: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case UInt8(ascii: "\""):
                return String(decoding: output, as: UTF8.self)
            case UInt8(ascii: "\\"):
                try escape(into: &output)
            case 0..<0x20:
                throw failure("unescaped control character")
            default:
                output.append(byte)
            }
        }
        throw failure("unterminated string")
    }

    private mutating func escape(into output: inout [UInt8]) throws {
        guard index < bytes.count else { throw failure("unterminated escape") }
        let byte = bytes[index]
        index += 1
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): output.append(byte)
        case UInt8(ascii: "b"): output.append(0x08)
        case UInt8(ascii: "f"): output.append(0x0C)
        case UInt8(ascii: "n"): output.append(0x0A)
        case UInt8(ascii: "r"): output.append(0x0D)
        case UInt8(ascii: "t"): output.append(0x09)
        case UInt8(ascii: "u"):
            var code = try hex4()
            if (0xD800..<0xDC00).contains(code) {
                guard take(UInt8(ascii: "\\")), take(UInt8(ascii: "u")) else { throw failure("lone surrogate") }
                let low = try hex4()
                guard (0xDC00..<0xE000).contains(low) else { throw failure("lone surrogate") }
                code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
            }
            guard let scalar = Unicode.Scalar(code) else { throw failure("lone surrogate") }
            output.append(contentsOf: Array(String(Character(scalar)).utf8))
        default: throw failure("unknown escape")
        }
    }

    private mutating func hex4() throws -> UInt32 {
        guard index + 4 <= bytes.count else { throw failure("short unicode escape") }
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let digit = Character(Unicode.Scalar(bytes[index])).hexDigitValue, bytes[index] < 0x80 else { throw failure("invalid unicode escape") }
            value = value << 4 | UInt32(digit)
            index += 1
        }
        return value
    }
}

/// The one JSON string encoding NIP-01 defines for event ids. Seven characters
/// are escaped; everything else is written verbatim.
enum CanonicalJSON {
    static func append(_ string: String, to output: inout [UInt8]) {
        output.append(UInt8(ascii: "\""))
        for byte in string.utf8 {
            switch byte {
            case 0x0A: output += [0x5C, UInt8(ascii: "n")]
            case 0x22: output += [0x5C, 0x22]
            case 0x5C: output += [0x5C, 0x5C]
            case 0x0D: output += [0x5C, UInt8(ascii: "r")]
            case 0x09: output += [0x5C, UInt8(ascii: "t")]
            case 0x08: output += [0x5C, UInt8(ascii: "b")]
            case 0x0C: output += [0x5C, UInt8(ascii: "f")]
            default: output.append(byte)
            }
        }
        output.append(UInt8(ascii: "\""))
    }

    static func append(_ tags: [[String]], to output: inout [UInt8]) {
        output.append(UInt8(ascii: "["))
        for (index, tag) in tags.enumerated() {
            if index > 0 { output.append(UInt8(ascii: ",")) }
            output.append(UInt8(ascii: "["))
            for (position, item) in tag.enumerated() {
                if position > 0 { output.append(UInt8(ascii: ",")) }
                append(item, to: &output)
            }
            output.append(UInt8(ascii: "]"))
        }
        output.append(UInt8(ascii: "]"))
    }

    static func string(_ value: String) -> String {
        var output: [UInt8] = []
        append(value, to: &output)
        return String(decoding: output, as: UTF8.self)
    }
}
