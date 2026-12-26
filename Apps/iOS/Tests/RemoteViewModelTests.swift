import XCTest
import MacLockerCore
@testable import ParentRemote

final class RemoteViewModelTests: XCTestCase {
    private final class MemoryStore: RemoteStateStore {
        var state: RemoteSavedState?
        func load() throws -> RemoteSavedState? { state }
        func save(_ value: RemoteSavedState) throws { state = value }
        func forget() throws { state = nil }
    }

    private final class Link: RemoteTransport {
        let answer: (Data) throws -> Data
        init(_ answer: @escaping (Data) throws -> Data) { self.answer = answer }
        func exchange(_ payload: Data, preferredName: String, validate: @escaping PacketValidator) async throws -> Data {
            try answer(payload)
        }
    }

    @MainActor
    func testDemoNeverContactsHardwareAndChangesDeadline() async throws {
        let offline = Link { _ in XCTFail("Demo must not contact a transport"); throw RemoteTransportError.disconnected }
        let model = RemoteViewModel(store: MemoryStore(), client: RemoteClient(wifi: offline, bluetooth: offline))
        model.enterDemo()
        XCTAssertEqual(model.link, .demo)
        XCTAssertNil(model.status?.lockedUntil)
        await model.lock(minutes: 5)
        let locked = try XCTUnwrap(model.status?.lockedUntil)
        await model.extend(minutes: 10)
        let extended = try XCTUnwrap(model.status?.lockedUntil)
        XCTAssertEqual(extended.timeIntervalSince(locked), 600, accuracy: 0.1)
        await model.unlock()
        XCTAssertNil(model.status?.lockedUntil)
        XCTAssertFalse(model.hasPending)
    }

    @MainActor
    func testUnconfirmedMutationJournalIsReconciledAfterRestart() async throws {
        let pairing = PairingInfo.generate(deviceId: UUID(), deviceName: "Test Mac", accountId: "child", accountName: "Test child")
        let store = MemoryStore()
        store.state = RemoteSavedState(pairing: pairing, pending: nil)
        var accepted: Request?
        var serverStatus = AccountStatus(accountId: pairing.accountId, accountName: pairing.accountName,
                                         revision: 0, lockedUntil: nil, enforcement: .simulation)
        func open(_ packet: Data) throws -> Request {
            try SecureWire.open(Request.self, packet: packet, secret: pairing.secret, direction: .request)
        }
        func packet(_ request: Request) throws -> Data {
            try SecureWire.seal(Reply(requestId: request.requestId, status: serverStatus), clientId: pairing.clientId,
                                secret: pairing.secret, direction: .reply)
        }
        let wifi = Link { data in
            let request = try open(data)
            if request.type == .lock {
                XCTAssertEqual(store.state?.pending?.requestId, request.requestId, "Persist before sending")
                accepted = request
                serverStatus = AccountStatus(accountId: pairing.accountId, accountName: pairing.accountName,
                                             revision: 1, lockedUntil: Date().addingTimeInterval(300), enforcement: .simulation)
                throw RemoteTransportError.disconnected
            }
            return try packet(request)
        }
        let bluetooth = Link { data in
            let request = try open(data)
            XCTAssertEqual(request.requestId, accepted?.requestId)
            throw RemoteTransportError.disconnected
        }
        let initial = RemoteViewModel(store: store, client: RemoteClient(wifi: wifi, bluetooth: bluetooth))
        await initial.refresh()
        await initial.lock(minutes: 5)
        XCTAssertTrue(initial.hasPending)
        XCTAssertFalse(initial.canModify)
        XCTAssertEqual(store.state?.pending?.requestId, accepted?.requestId)

        var lookupCount = 0
        let reconnect = Link { data in
            let request = try open(data)
            if request.type == .getCommandResult {
                lookupCount += 1
                XCTAssertEqual(request.resultRequestId, accepted?.requestId)
            } else {
                XCTAssertEqual(request.type, .getCapabilities)
            }
            return try packet(request)
        }
        let restored = RemoteViewModel(store: store, client: RemoteClient(wifi: reconnect, bluetooth: bluetooth))
        XCTAssertTrue(restored.hasPending)
        await restored.refresh()
        XCTAssertEqual(lookupCount, 1)
        XCTAssertFalse(restored.hasPending)
        XCTAssertNil(store.state?.pending)
        XCTAssertTrue(restored.canModify)
        XCTAssertEqual(restored.status, serverStatus)
    }
}
