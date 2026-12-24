// A plain JSON tree. The scene keeps the original tree of every record it reads, so fields this port
// does not understand yet (SolidCraft links, designer presets, baked meshes, animation) survive an
// open-and-save round trip untouched.
import Foundation

public enum JSONValue: Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public static func parse(_ data: Data) throws -> JSONValue {
        try from(JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }
    static func from(_ any: Any) -> JSONValue {
        switch any {
        case let n as NSNumber:
            return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String: return .string(s)
        case let a as [Any]: return .array(a.map(from))
        case let o as [String: Any]: return .object(o.mapValues(from))
        default: return .null
        }
    }
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return NSNumber(value: b)
        case .number(let d):
            if d == d.rounded(), abs(d) < 9e15 { return NSNumber(value: Int64(d)) }
            return NSNumber(value: d)
        case .string(let s): return s
        case .array(let a): return a.map(\.any)
        case .object(let o): return o.mapValues(\.any)
        }
    }
    public func data(pretty: Bool = true) throws -> Data {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        if pretty { options.insert(.prettyPrinted) }
        return try JSONSerialization.data(withJSONObject: any, options: options)
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
    public var isNull: Bool { self == .null }
    public var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var double: Double? { if case .number(let d) = self { return d }; return nil }
    public var float: Float? { double.map { Float($0) } }
    public var int: Int? { double.flatMap { Int(exactly: $0) } }
    public var floats: [Float]? {
        guard let a = array else { return nil }
        let f = a.compactMap(\.float)
        return f.count == a.count ? f : nil
    }

    /// The shortest decimal that reads back as the same Float (0.1, not 0.10000000149).
    public static func f(_ v: Float) -> JSONValue { .number(Double("\(v)") ?? Double(v)) }
    public static func v3(_ v: V3) -> JSONValue { .array([f(v.x), f(v.y), f(v.z)]) }
    public static func v2(_ v: V2) -> JSONValue { .array([f(v.x), f(v.y)]) }
    public static func v4(_ v: V4) -> JSONValue { .array([f(v.x), f(v.y), f(v.z), f(v.w)]) }
}
