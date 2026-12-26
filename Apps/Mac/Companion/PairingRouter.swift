import Foundation
import Security
import MacLockerCore

struct HostCredential: Codable, Identifiable, Sendable {
    let info: PairingInfo
    let pairedAt: Date
    var id: UUID { info.clientId }
}

/// The invitation is short-lived and in memory; accepted credentials survive
/// application restarts via the macOS Keychain. No key is written to preferences.
actor PairingRouter {
    private struct Invitation {
        let info: PairingInfo
        let expiresAt: Date
    }
    private let deviceId: UUID
    private let deviceName: String
    private let accountId: String
    private let accountName: String
    private let engine: PolicyEngine
    private let experimental: Bool
    private let keychain: CredentialVault
    private var credentials: [HostCredential]
    private var invitation: Invitation?
    private let changed: @Sendable () -> Void
    private var active = true

    init(deviceId: UUID, deviceName: String, accountId: String, accountName: String,
         engine: PolicyEngine, experimental: Bool, changed: @escaping @Sendable () -> Void) throws {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.accountId = accountId
        self.accountName = accountName
        self.engine = engine
        self.experimental = experimental
        let vault = CredentialVault()
        self.keychain = vault
        self.credentials = try vault.load()
        self.changed = changed
    }

    func setActive(_ active: Bool) { self.active = active }

    func invite() -> PairingInfo {
        let info = PairingInfo.generate(deviceId: deviceId, deviceName: deviceName, accountId: accountId, accountName: accountName)
        invitation = Invitation(info: info, expiresAt: Date().addingTimeInterval(300))
        changed()
        return info
    }

    func cancelInvite() {
        invitation = nil
        changed()
    }

    func activeInvite() -> PairingInfo? {
        guard let invitation, invitation.expiresAt > Date() else {
            self.invitation = nil
            return nil
        }
        return invitation.info
    }

    func paired() -> [HostCredential] {
        credentials.filter { $0.info.deviceId == deviceId && $0.info.accountId == accountId }
    }

    func revoke(_ id: UUID) throws {
        let kept = credentials.filter { $0.id != id }
        try keychain.save(kept)
        credentials = kept
        changed()
    }

    private func checkedHandle(_ request: Request) async throws -> Reply {
        if experimental {
            let current = try await engine.status()
            let actual = try LabIPC.send(.init(action: .status, accountId: accountId, until: nil))
            guard current.lockedUntil == actual.deadline else {
                throw LabIPC.Failure(reason: "Lab helper state is unknown or inconsistent.")
            }
        }
        let reply = try await engine.handle(request)
        changed()
        return reply
    }

    func process(_ packet: Data) async -> Data? {
        guard active else { return nil }
        do {
            let clientId = try SecureWire.clientId(in: packet)
            if let credential = credentials.first(where: { $0.id == clientId && $0.info.deviceId == deviceId && $0.info.accountId == accountId }) {
                let request = try SecureWire.open(Request.self, packet: packet, secret: credential.info.secret, direction: .request)
                let reply = try await checkedHandle(request)
                return try SecureWire.seal(reply, clientId: clientId, secret: credential.info.secret, direction: .reply)
            }
            guard let invitation, invitation.expiresAt > Date(), invitation.info.clientId == clientId else { return nil }
            let request = try SecureWire.open(Request.self, packet: packet, secret: invitation.info.secret, direction: .request)
            guard request.accountId == accountId,
                  request.protocolVersion == 1,
                  abs(Date().timeIntervalSince(request.sentAt)) < 300,
                  request.type == .getStatus || request.type == .getCapabilities else { return nil }

            // Claim before awaiting the engine. A duplicate request over both
            // transports now finds the same enrolled client, not a second invitation.
            let credential = HostCredential(info: invitation.info, pairedAt: Date())
            let enrolled = credentials + [credential]
            try keychain.save(enrolled)
            credentials = enrolled
            self.invitation = nil
            changed()
            let reply = try await checkedHandle(request)
            return try SecureWire.seal(reply, clientId: clientId, secret: credential.info.secret, direction: .reply)
        } catch {
            // Authentication failures get no information about the host.
            // Engine/storage failures are reflected in the local UI and a retry is safe.
            return nil
        }
    }
}

private struct CredentialVault {
    private let service = "com.dimonsmart.maclocker.host-pairings"
    private let account = "phone-credentials"
    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> [HostCredential] {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let bytes = item as? Data else { throw VaultError(status: status) }
        return try JSONDecoder().decode([HostCredential].self, from: bytes)
    }

    func save(_ credentials: [HostCredential]) throws {
        let bytes = try JSONEncoder().encode(credentials)
        var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var query = base
            query[kSecValueData as String] = bytes
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw VaultError(status: status) }
    }
}

private struct VaultError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? { "Unable to access the host Keychain (\(status))." }
}
