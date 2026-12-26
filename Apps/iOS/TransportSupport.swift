import Foundation

/// Every operation uses a new connection and exactly one length-prefixed request/response.
/// The application-level request is authenticated independently of the link.
enum RemoteTransportError: LocalizedError {
    case unavailable(String)
    case timedOut(String)
    case invalidFrame
    case disconnected
    case pairingMissing
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .unavailable(let reason): return reason
        case .timedOut(let link): return "\(link) did not respond."
        case .invalidFrame: return "The Mac sent an invalid message."
        case .disconnected: return "The connection to the Mac was interrupted."
        case .pairingMissing: return "Pair with a Mac first."
        case .unexpectedResponse: return "The Mac returned an unexpected response."
        }
    }
}

typealias PacketValidator = @Sendable (Data) -> Bool

/// The discovery name is only a preference. A discovered peer is never trusted
/// until it returns an authenticated reply for this exact request.
protocol RemoteTransport {
    func exchange(_ payload: Data, preferredName: String, validate: @escaping PacketValidator) async throws -> Data
}
