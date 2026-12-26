import Foundation
import MacLockerCore

enum ConnectionLink: String {
    case wifi = "Wi-Fi"
    case bluetooth = "Bluetooth"
    case offline = "Offline"
    case demo = "Demo"
}

/// Only an authenticated response for this exact request is accepted. A failed
/// first link is retried using the *same sealed packet* on the second link.
struct RemoteClient {
    let wifi: any RemoteTransport
    let bluetooth: any RemoteTransport

    init(wifi: any RemoteTransport = WiFiTransport(), bluetooth: any RemoteTransport = BluetoothTransport()) {
        self.wifi = wifi
        self.bluetooth = bluetooth
    }

    func send(_ request: Request, pairing: PairingInfo) async throws -> (Reply, ConnectionLink) {
        let packet = try SecureWire.seal(request, clientId: pairing.clientId, secret: pairing.secret, direction: .request)
        let validate: PacketValidator = { response in
            guard (try? SecureWire.clientId(in: response)) == pairing.clientId,
                  let reply = try? SecureWire.open(Reply.self, packet: response, secret: pairing.secret, direction: .reply) else { return false }
            return reply.requestId == request.requestId && reply.status.accountId == pairing.accountId
        }
        let links: [(any RemoteTransport, ConnectionLink)] = [(wifi, .wifi), (bluetooth, .bluetooth)]
        var failures: [String] = []
        for (transport, link) in links {
            try Task.checkCancellation()
            do {
                let bytes = try await transport.exchange(packet, preferredName: pairing.deviceId.uuidString, validate: validate)
                guard validate(bytes) else { throw RemoteTransportError.unexpectedResponse }
                let reply = try SecureWire.open(Reply.self, packet: bytes, secret: pairing.secret, direction: .reply)
                return (reply, link)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append("\(link.rawValue): \(error.localizedDescription)")
            }
        }
        throw RemoteTransportError.unavailable(failures.joined(separator: "\n"))
    }
}
