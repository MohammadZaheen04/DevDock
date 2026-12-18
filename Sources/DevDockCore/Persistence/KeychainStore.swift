import Foundation
import Security

/// Abstraction for storing secret environment variable values safely outside plain JSON files.
public protocol SecretStoring: Sendable {
    func setSecret(_ value: String, projectID: UUID, key: String) throws
    func getSecret(projectID: UUID, key: String) throws -> String?
    func deleteSecret(projectID: UUID, key: String) throws
    func deleteAllSecrets(for projectID: UUID, keys: [String])
}

public enum SecretStoreError: Error, LocalizedError, Sendable {
    case encodingFailed
    case keychainFailure(status: OSStatus)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Unable to encode secret value as UTF-8."
        case .keychainFailure(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))."
        }
    }
}

/// macOS Keychain-backed secret store for sensitive project environment variables.
public final class KeychainSecretStore: SecretStoring, @unchecked Sendable {
    private let service: String

    public init(service: String = "com.devdock.env-secrets") {
        self.service = service
    }

    private func accountKey(projectID: UUID, key: String) -> String {
        "\(projectID.uuidString)::\(key)"
    }

    public func setSecret(_ value: String, projectID: UUID, key: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw SecretStoreError.encodingFailed
        }

        let account = accountKey(projectID: projectID, key: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw SecretStoreError.keychainFailure(status: updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            throw SecretStoreError.keychainFailure(status: addStatus)
        }
    }

    public func getSecret(projectID: UUID, key: String) throws -> String? {
        let account = accountKey(projectID: projectID, key: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainFailure(status: status)
        }
        guard let data = result as? Data, let decoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        return decoded
    }

    public func deleteSecret(projectID: UUID, key: String) throws {
        let account = accountKey(projectID: projectID, key: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw SecretStoreError.keychainFailure(status: status)
        }
    }

    public func deleteAllSecrets(for projectID: UUID, keys: [String]) {
        for key in keys {
            try? deleteSecret(projectID: projectID, key: key)
        }
    }
}

/// In-memory secret store used in automated tests to avoid Keychain prompts.
public final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    private func compositeKey(projectID: UUID, key: String) -> String {
        "\(projectID.uuidString)::\(key)"
    }

    public func setSecret(_ value: String, projectID: UUID, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[compositeKey(projectID: projectID, key: key)] = value
    }

    public func getSecret(projectID: UUID, key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[compositeKey(projectID: projectID, key: key)]
    }

    public func deleteSecret(projectID: UUID, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: compositeKey(projectID: projectID, key: key))
    }

    public func deleteAllSecrets(for projectID: UUID, keys: [String]) {
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            storage.removeValue(forKey: compositeKey(projectID: projectID, key: key))
        }
    }
}
