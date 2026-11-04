import Foundation

/// Thin wrapper around `JSONSerialization` output for tolerant, path-style reads.
public struct JSON: CustomStringConvertible, @unchecked Sendable {
    public let raw: Any?

    public init(_ raw: Any?) { self.raw = raw }

    public init(data: Data) throws {
        self.raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    public subscript(key: String) -> JSON {
        JSON((raw as? [String: Any])?[key])
    }

    public subscript(index: Int) -> JSON {
        guard let arr = raw as? [Any], index >= 0, index < arr.count else { return JSON(nil) }
        return JSON(arr[index])
    }

    public var isNull: Bool { raw == nil || raw is NSNull }
    public var exists: Bool { !isNull }
    public var string: String? { raw as? String }
    public var int: Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }
    public var double: Double? {
        if let d = raw as? Double { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        return nil
    }
    public var bool: Bool? {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        if let s = raw as? String { return s.lowercased() == "true" }
        return nil
    }
    public var array: [JSON] { (raw as? [Any])?.map(JSON.init) ?? [] }
    public var dictionary: [String: JSON] {
        (raw as? [String: Any])?.mapValues(JSON.init) ?? [:]
    }
    public var object: [String: Any]? { raw as? [String: Any] }

    public var description: String {
        guard let raw, !(raw is NSNull) else { return "null" }
        if let data = try? JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed, .sortedKeys]),
           let s = String(data: data, encoding: .utf8) { return s }
        return String(describing: raw)
    }

    public static func encode(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
