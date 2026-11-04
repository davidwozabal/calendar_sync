import Foundation
import Security

public protocol TokenStorage: AnyObject, Sendable {
    func load(key: String) throws -> Data?
    func save(key: String, data: Data) throws
    func delete(key: String) throws
}

public struct KeychainError: Error, LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? {
        let msg = SecCopyErrorMessageString(status, nil).map { String($0) } ?? "OSStatus \(status)"
        return "Keychain error: \(msg)"
    }
}

/// Stores tokens as generic passwords in the login keychain.
public final class KeychainTokenStorage: TokenStorage, @unchecked Sendable {
    public let service: String

    public init(service: String) {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    public func load(key: String) throws -> Data? {
        var q = baseQuery(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return item as? Data
    }

    public func save(key: String, data: Data) throws {
        let q = baseQuery(key)
        let attrs: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "CalendarSync (\(key))"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete(key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Stores tokens as files with mode 0600. Used by the CLI when the keychain is not
/// wanted, and in tests.
public final class FileTokenStorage: TokenStorage, @unchecked Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func url(_ key: String) -> URL {
        directory.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_") + ".token.json")
    }

    public func load(key: String) throws -> Data? {
        let u = url(key)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        return try Data(contentsOf: u)
    }

    public func save(key: String, data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url(key), options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(key).path)
    }

    public func delete(key: String) throws {
        let u = url(key)
        if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
    }
}

public final class InMemoryTokenStorage: TokenStorage, @unchecked Sendable {
    private var store: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func load(key: String) throws -> Data? { lock.lock(); defer { lock.unlock() }; return store[key] }
    public func save(key: String, data: Data) throws { lock.lock(); store[key] = data; lock.unlock() }
    public func delete(key: String) throws { lock.lock(); store.removeValue(forKey: key); lock.unlock() }
}
