import Foundation

/// A dynamic JSON value. The server's payloads vary by event type and server version, so the
/// app reads them tolerantly: a missing or mistyped field reads as its default, never a crash.
enum JSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(data: Data) throws {
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        self = JSON(any: obj)
    }

    init(any: Any?) {
        switch any {
        case nil, is NSNull: self = .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { JSON(any: $0) })
        case let d as [String: Any]: self = .object(d.mapValues { JSON(any: $0) })
        default: self = .null
        }
    }

    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n):
            if n.rounded() == n, abs(n) < 9e15 { return Int64(n) }
            return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.any }
        case .object(let o): return o.mapValues { $0.any }
        }
    }

    func data(pretty: Bool = false) -> Data {
        var opts: JSONSerialization.WritingOptions = [.fragmentsAllowed, .withoutEscapingSlashes]
        if pretty { opts.insert(.prettyPrinted); opts.insert(.sortedKeys) }
        return (try? JSONSerialization.data(withJSONObject: any, options: opts)) ?? Data("null".utf8)
    }

    func text(pretty: Bool = false) -> String { String(decoding: data(pretty: pretty), as: UTF8.self) }

    subscript(key: String) -> JSON {
        if case .object(let o) = self { return o[key] ?? .null }
        return .null
    }

    subscript(index: Int) -> JSON {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return .null
    }

    var isNull: Bool { if case .null = self { return true } else { return false } }
    var exists: Bool { !isNull }

    var string: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return Int64(exactly: n).map { String($0) } ?? String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return ""
        }
    }
    var stringOrNil: String? { if case .string(let s) = self { return s } else { return nil } }
    var int: Int {
        switch self {
        case .number(let n): return JSON.clampInt(n)
        case .string(let s): return Int(s) ?? 0
        case .bool(let b): return b ? 1 : 0
        default: return 0
        }
    }
    var int64: Int64 {
        switch self {
        case .number(let n): return Int64(JSON.clampInt(n))
        case .string(let s): return Int64(s) ?? 0
        default: return 0
        }
    }
    var intOrNil: Int? { if case .number(let n) = self, n.isFinite { return JSON.clampInt(n) } else { return nil } }
    /// A time as Unix milliseconds: a number of ms, or an RFC 3339 string (Go's time.Time).
    var timeMs: Int64 {
        switch self {
        case .number: return int64
        case .string(let s):
            if let n = Int64(s) { return n }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return Int64(d.timeIntervalSince1970 * 1000) }
            f.formatOptions = [.withInternetDateTime]
            if let d = f.date(from: s) { return Int64(d.timeIntervalSince1970 * 1000) }
            return 0
        default: return 0
        }
    }

    /// A number as Int without trapping: NaN is 0, out-of-range values clamp.
    static func clampInt(_ n: Double) -> Int {
        guard n.isFinite else { return 0 }
        if n >= 9.2e18 { return Int.max }
        if n <= -9.2e18 { return Int.min }
        return Int(n)
    }
    var double: Double {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s) ?? 0
        default: return 0
        }
    }
    var bool: Bool {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s == "true" || s == "1"
        default: return false
        }
    }
    var boolOrNil: Bool? { if case .bool(let b) = self { return b } else { return nil } }
    var array: [JSON] { if case .array(let a) = self { return a } else { return [] } }
    var object: [String: JSON] { if case .object(let o) = self { return o } else { return [:] } }
    var strings: [String] { array.compactMap { $0.stringOrNil } }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral, ExpressibleByFloatLiteral
{
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(nilLiteral: ()) { self = .null }
}

extension JSON {
    static func str(_ s: String) -> JSON { .string(s) }
    static func num(_ n: Int) -> JSON { .number(Double(n)) }
    static func num64(_ n: Int64) -> JSON { .number(Double(n)) }
}
