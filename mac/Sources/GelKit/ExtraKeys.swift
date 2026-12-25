import Foundation

// Keys of a project file this version doesn't know (written by a newer one, by a script or by hand) are kept through loading and
// saving, at the top level and on each gel, so an older version never drops what a newer one added.

/// Any JSON value, as it was read.
public enum JSONExtra: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case number(Double)
    case string(String)
    case list([JSONExtra])
    case object([String: JSONExtra])

    public init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: ExtraKey.self) {
            var o: [String: JSONExtra] = [:]
            for k in c.allKeys { o[k.stringValue] = try c.decode(JSONExtra.self, forKey: k) }
            self = .object(o)
            return
        }
        if var c = try? decoder.unkeyedContainer() {
            var l: [JSONExtra] = []
            while !c.isAtEnd { l.append(try c.decode(JSONExtra.self)) }
            self = .list(l)
            return
        }
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = d.isFinite ? .number(d) : .null }   // JSON5's NaN can't be written back
        else { self = .string(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .object(let o):
            var c = encoder.container(keyedBy: ExtraKey.self)
            for (k, v) in o { try c.encode(v, forKey: ExtraKey(k)) }
        case .list(let l):
            var c = encoder.unkeyedContainer()
            for v in l { try c.encode(v) }
        case .null: var c = encoder.singleValueContainer(); try c.encodeNil()
        case .bool(let b): var c = encoder.singleValueContainer(); try c.encode(b)
        case .int(let i): var c = encoder.singleValueContainer(); try c.encode(i)
        case .number(let d): var c = encoder.singleValueContainer(); try c.encode(d)
        case .string(let s): var c = encoder.singleValueContainer(); try c.encode(s)
        }
    }

    /// The keys of the object `decoder` is at that `known` doesn't have. One that can't be read is left out, never an error.
    static func unknown(in decoder: Decoder, known: Set<String>) -> [String: JSONExtra] {
        guard let c = try? decoder.container(keyedBy: ExtraKey.self) else { return [:] }
        var out: [String: JSONExtra] = [:]
        for k in c.allKeys where !known.contains(k.stringValue) { out[k.stringValue] = try? c.decode(JSONExtra.self, forKey: k) }
        return out
    }

    static func write(_ extra: [String: JSONExtra], to encoder: Encoder) throws {
        guard !extra.isEmpty else { return }
        var c = encoder.container(keyedBy: ExtraKey.self)
        for (k, v) in extra { try c.encode(v, forKey: ExtraKey(k)) }
    }
}

struct ExtraKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
