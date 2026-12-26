import Foundation
import CryptoKit

public enum ProtocolFailure: Error, Equatable {
    case invalidPairing, invalidPacket, invalidSecret, invalidFrame, frameTooLarge
}

public enum TransportConstants {
    public static let bonjourType = "_maclocker._tcp"
    public static let bleService = "5C8D01B1-E82E-45C2-9A98-4C96A0A50D30"
    public static let bleWrite = "5C8D01B2-E82E-45C2-9A98-4C96A0A50D30"
    public static let bleNotify = "5C8D01B3-E82E-45C2-9A98-4C96A0A50D30"
}

public struct PairingInfo: Codable, Equatable, Sendable {
    public let deviceId: UUID
    public let deviceName: String
    public let clientId: UUID
    public let secret: Data
    public let accountId: String
    public let accountName: String

    public init(deviceId: UUID, deviceName: String, clientId: UUID, secret: Data, accountId: String, accountName: String) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.clientId = clientId
        self.secret = secret
        self.accountId = accountId
        self.accountName = accountName
    }

    public static func generate(deviceId: UUID, deviceName: String, accountId: String, accountName: String) -> Self {
        let key = SymmetricKey(size: .bits256)
        return Self(deviceId: deviceId, deviceName: deviceName, clientId: UUID(),
                    secret: key.withUnsafeBytes { Data($0) }, accountId: accountId, accountName: accountName)
    }

    public func qrString() throws -> String {
        try validate()
        return "maclocker:v1:" + (try JSONEncoder().encode(self)).base64EncodedString()
    }

    public static func parse(_ text: String) throws -> Self {
        let prefix = "maclocker:v1:"
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.hasPrefix(prefix), normalized.utf8.count <= 4096,
              let data = Data(base64Encoded: String(normalized.dropFirst(prefix.count))) else {
            throw ProtocolFailure.invalidPairing
        }
        let info = try JSONDecoder().decode(Self.self, from: data)
        try info.validate()
        return info
    }

    private func validate() throws {
        guard secret.count == 32, !accountId.isEmpty, accountId.utf8.count <= 128,
              !accountName.isEmpty, accountName.utf8.count <= 256,
              !deviceName.isEmpty, deviceName.utf8.count <= 256 else { throw ProtocolFailure.invalidPairing }
    }
}

public enum CommandKind: String, Codable, Sendable {
    case getCapabilities = "GetCapabilities"
    case getStatus = "GetStatus"
    case lock = "Lock"
    case extend = "Extend"
    case unlock = "Unlock"
    case getCommandResult = "GetCommandResult"
}

public struct Request: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let requestId: UUID
    public let sentAt: Date
    public let type: CommandKind
    public let accountId: String
    public let durationSeconds: Int?
    public let expectedRevision: Int?
    public let resultRequestId: UUID?

    public init(type: CommandKind, accountId: String, durationSeconds: Int? = nil,
                expectedRevision: Int? = nil, resultRequestId: UUID? = nil, requestId: UUID = UUID(),
                sentAt: Date = Date(), protocolVersion: Int = 1) {
        self.protocolVersion = protocolVersion
        self.requestId = requestId
        self.sentAt = sentAt
        self.type = type
        self.accountId = accountId
        self.durationSeconds = durationSeconds
        self.expectedRevision = expectedRevision
        self.resultRequestId = resultRequestId
    }
}

public enum EnforcementMode: String, Codable, Sendable {
    case simulation, experimental
}

public struct AccountStatus: Codable, Equatable, Sendable {
    public let accountId: String
    public let accountName: String
    public let revision: Int
    public let lockedUntil: Date?
    public let enforcement: EnforcementMode
    public let detail: String?

    public init(accountId: String, accountName: String, revision: Int, lockedUntil: Date?,
                enforcement: EnforcementMode, detail: String? = nil) {
        self.accountId = accountId
        self.accountName = accountName
        self.revision = revision
        self.lockedUntil = lockedUntil
        self.enforcement = enforcement
        self.detail = detail
    }
}

public enum CommandError: String, Codable, Sendable {
    case invalidRequest, staleRevision, invalidDuration, unauthorized, enforcementFailed, notFound
}

public struct Capabilities: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let maxDurationSeconds: Int
    public let commands: [CommandKind]
    public init(maxDurationSeconds: Int = 7200) {
        protocolVersion = 1
        self.maxDurationSeconds = maxDurationSeconds
        commands = [.getCapabilities, .getStatus, .lock, .extend, .unlock, .getCommandResult]
    }
}

public struct Reply: Codable, Equatable, Sendable {
    public let requestId: UUID
    public let status: AccountStatus
    public let error: CommandError?
    public let message: String?
    public let capabilities: Capabilities?

    public init(requestId: UUID, status: AccountStatus, error: CommandError? = nil,
                message: String? = nil, capabilities: Capabilities? = nil) {
        self.requestId = requestId
        self.status = status
        self.error = error
        self.message = message
        self.capabilities = capabilities
    }
}

public enum WireDirection: String, Sendable { case request, reply }

/// Both transports carry the exact same authenticated encrypted packet.
/// AAD binds the visible key selector and message direction; a reply cannot be replayed as a request.
public enum SecureWire {
    private static let version: UInt8 = 1
    private static let headerLength = 17
    public static func seal<T: Encodable>(_ value: T, clientId: UUID, secret: Data,
                                           direction: WireDirection) throws -> Data {
        guard secret.count == 32 else { throw ProtocolFailure.invalidSecret }
        var header = Data([version])
        var uuid = clientId.uuid
        withUnsafeBytes(of: &uuid) { header.append(contentsOf: $0) }
        let plain = try JSONEncoder().encode(value)
        guard plain.count <= FrameCodec.maxPacketSize - headerLength - 28 else { throw ProtocolFailure.frameTooLarge }
        let box = try ChaChaPoly.seal(plain, using: SymmetricKey(data: secret),
                                      authenticating: aad(header, direction))
        header.append(box.combined)
        return header
    }

    public static func clientId(in packet: Data) throws -> UUID {
        guard (headerLength + 28...FrameCodec.maxPacketSize).contains(packet.count),
              packet.first == version else { throw ProtocolFailure.invalidPacket }
        let b = Array(packet.prefix(headerLength).dropFirst())
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    public static func open<T: Decodable>(_ type: T.Type, packet: Data, secret: Data,
                                           direction: WireDirection) throws -> T {
        guard secret.count == 32 else { throw ProtocolFailure.invalidSecret }
        _ = try clientId(in: packet)
        let header = Data(packet.prefix(headerLength))
        let box = try ChaChaPoly.SealedBox(combined: Data(packet.dropFirst(headerLength)))
        let data = try ChaChaPoly.open(box, using: SymmetricKey(data: secret),
                                       authenticating: aad(header, direction))
        return try JSONDecoder().decode(type, from: data)
    }

    private static func aad(_ header: Data, _ direction: WireDirection) -> Data {
        var result = header
        result.append(contentsOf: ("MacLocker/v1/" + direction.rawValue).utf8)
        return result
    }
}

public struct FrameCodec: Sendable {
    public static let maxPacketSize = 65_536
    private var buffer = Data()
    public init() {}

    public static func frame(_ packet: Data) throws -> Data {
        guard !packet.isEmpty, packet.count <= maxPacketSize else { throw ProtocolFailure.frameTooLarge }
        var size = UInt32(packet.count).bigEndian
        var output = withUnsafeBytes(of: &size) { Data($0) }
        output.append(packet)
        return output
    }

    public mutating func append(_ bytes: Data) throws -> [Data] {
        // Incremental bounded buffering: valid coalesced frames may total over one packet.
        // Consume one prefix/payload at a time; allocate at most maxPacketSize + 4 internally.
        var cursor = bytes.startIndex
        var result = [Data]()
        while cursor < bytes.endIndex {
            if buffer.count < 4 {
                let take = min(4 - buffer.count, bytes.distance(from: cursor, to: bytes.endIndex))
                let end = bytes.index(cursor, offsetBy: take)
                buffer.append(contentsOf: bytes[cursor..<end])
                cursor = end
                if buffer.count < 4 { break }
            }
            let size = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard size > 0, size <= Self.maxPacketSize else {
                buffer.removeAll()
                throw ProtocolFailure.invalidFrame
            }
            let take = min(size + 4 - buffer.count, bytes.distance(from: cursor, to: bytes.endIndex))
            let end = bytes.index(cursor, offsetBy: take)
            buffer.append(contentsOf: bytes[cursor..<end])
            cursor = end
            if buffer.count == size + 4 {
                result.append(Data(buffer.dropFirst(4)))
                buffer.removeAll(keepingCapacity: true)
            }
        }
        return result
    }
}
