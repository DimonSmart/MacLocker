import Foundation
import Security
import MacLockerCore

struct KeychainFailure: LocalizedError {
    let status: OSStatus
    var errorDescription: String? { "Could not access the iPhone's secure storage (\(status))." }
}

/// Store the pairing secret and the outstanding request journal in a single
/// device-only Keychain item. Atomic updates keep a pending command attached to
/// its own pairing, even if the app terminates between request and response.
struct RemoteSavedState: Codable {
    var pairing: PairingInfo
    var pending: Request?
}

protocol RemoteStateStore {
    func load() throws -> RemoteSavedState?
    func save(_ value: RemoteSavedState) throws
    func forget() throws
}

struct PairingStore: RemoteStateStore {
    private static let service = "com.dimonsmart.maclocker.parentremote"
    private static let account = "paired-mac"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> RemoteSavedState? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
        guard let data = result as? Data else { throw KeychainFailure(status: errSecDecode) }
        return try JSONDecoder().decode(RemoteSavedState.self, from: data)
    }

    func save(_ value: RemoteSavedState) throws {
        let data = try JSONEncoder().encode(value)
        let updates: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            updates.forEach { item[$0.key] = $0.value }
            let inserted = SecItemAdd(item as CFDictionary, nil)
            guard inserted == errSecSuccess else { throw KeychainFailure(status: inserted) }
        } else if status != errSecSuccess {
            throw KeychainFailure(status: status)
        }
    }

    func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainFailure(status: status) }
    }
}
