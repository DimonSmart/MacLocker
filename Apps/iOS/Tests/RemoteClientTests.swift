import XCTest
import MacLockerCore
@testable import ParentRemote

final class RemoteClientTests: XCTestCase {
    private final class FakeLink: RemoteTransport {
        var payloads: [Data] = []
        let answer: (Data, PacketValidator) throws -> Data

        init(_ answer: @escaping (Data, PacketValidator) throws -> Data) {
            self.answer = answer
        }

        func exchange(_ payload: Data, preferredName: String, validate: @escaping PacketValidator) async throws -> Data {
            payloads.append(payload)
            return try answer(payload, validate)
        }
    }

    private func pairing() -> PairingInfo {
        .generate(deviceId: UUID(), deviceName: "Test Mac", accountId: "test", accountName: "Test account")
    }

    private func reply(to packet: Data, pairing: PairingInfo, requestId: UUID? = nil, accountId: String? = nil,
                       clientId: UUID? = nil) throws -> Data {
        let request = try SecureWire.open(Request.self, packet: packet, secret: pairing.secret, direction: .request)
        let status = AccountStatus(accountId: accountId ?? pairing.accountId, accountName: pairing.accountName,
                                   revision: 1, lockedUntil: nil, enforcement: .simulation)
        let reply = Reply(requestId: requestId ?? request.requestId, status: status)
        return try SecureWire.seal(reply, clientId: clientId ?? pairing.clientId, secret: pairing.secret, direction: .reply)
    }

    func testWiFiPreferredWhenAuthenticatedReplyArrives() async throws {
        let pairing = pairing()
        let wifi = FakeLink { packet, validate in
            let reply = try self.reply(to: packet, pairing: pairing)
            XCTAssertTrue(validate(reply))
            return reply
        }
        let bluetooth = FakeLink { _, _ in XCTFail("Bluetooth should not be used"); throw RemoteTransportError.disconnected }
        let request = Request(type: .getStatus, accountId: pairing.accountId)
        let (response, link) = try await RemoteClient(wifi: wifi, bluetooth: bluetooth).send(request, pairing: pairing)
        XCTAssertEqual(link, .wifi)
        XCTAssertEqual(response.requestId, request.requestId)
        XCTAssertTrue(bluetooth.payloads.isEmpty)
    }

    func testFailoverReusesIdenticalEncryptedMutationAfterLostReply() async throws {
        let pairing = pairing()
        let wifi = FakeLink { _, _ in throw RemoteTransportError.disconnected }
        let bluetooth = FakeLink { packet, validate in
            let reply = try self.reply(to: packet, pairing: pairing)
            XCTAssertTrue(validate(reply))
            return reply
        }
        let request = Request(type: .extend, accountId: pairing.accountId, durationSeconds: 300, expectedRevision: 7)
        let (response, link) = try await RemoteClient(wifi: wifi, bluetooth: bluetooth).send(request, pairing: pairing)
        XCTAssertEqual(link, .bluetooth)
        XCTAssertEqual(response.requestId, request.requestId)
        XCTAssertEqual(wifi.payloads.count, 1)
        XCTAssertEqual(bluetooth.payloads, wifi.payloads)
        let sent = try XCTUnwrap(bluetooth.payloads.first)
        XCTAssertEqual(try SecureWire.open(Request.self, packet: sent, secret: pairing.secret, direction: .request), request)
    }

    func testDiscoveryCannotTrustWrongRequestAccountOrClient() async throws {
        let pairing = pairing()
        let wifi = FakeLink { packet, validate in
            XCTAssertFalse(validate(Data([0, 1, 2])))
            XCTAssertFalse(validate(try self.reply(to: packet, pairing: pairing, requestId: UUID())))
            XCTAssertFalse(validate(try self.reply(to: packet, pairing: pairing, accountId: "other")))
            XCTAssertFalse(validate(try self.reply(to: packet, pairing: pairing, clientId: UUID())))
            // Even if a defective transport forwards an invalid response, the
            // client checks it one more time at the link boundary.
            return try self.reply(to: packet, pairing: pairing, requestId: UUID())
        }
        let bluetooth = FakeLink { packet, _ in try self.reply(to: packet, pairing: pairing) }
        let request = Request(type: .getStatus, accountId: pairing.accountId)
        let (_, link) = try await RemoteClient(wifi: wifi, bluetooth: bluetooth).send(request, pairing: pairing)
        XCTAssertEqual(link, .bluetooth)
    }

    func testCancellationNeverStartsSecondTransport() async {
        let pairing = pairing()
        let wifi = FakeLink { _, _ in throw CancellationError() }
        let bluetooth = FakeLink { _, _ in XCTFail("A cancelled action must not fail over"); throw RemoteTransportError.disconnected }
        do {
            _ = try await RemoteClient(wifi: wifi, bluetooth: bluetooth).send(Request(type: .getStatus, accountId: pairing.accountId), pairing: pairing)
            XCTFail("Expected cancellation")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertTrue(bluetooth.payloads.isEmpty)
    }
}
