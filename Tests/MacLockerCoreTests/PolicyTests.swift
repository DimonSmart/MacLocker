import Foundation
import XCTest
@testable import MacLockerCore

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return time }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; time = time.addingTimeInterval(seconds) }
}

private final class MemoryStore: PolicyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: PolicySnapshot?
    func load() throws -> PolicySnapshot? { lock.lock(); defer { lock.unlock() }; return snapshot }
    func save(_ value: PolicySnapshot) throws { lock.lock(); defer { lock.unlock() }; snapshot = value }
}

private final class RecordingEnforcer: PolicyEnforcer, @unchecked Sendable {
    private let lock = NSLock()
    private var history = [Date?]()
    func setRestriction(accountId: String, until: Date?) throws { lock.lock(); defer { lock.unlock() }; history.append(until) }
    var calls: [Date?] { lock.lock(); defer { lock.unlock() }; return history }
}

final class PolicyTests: XCTestCase {
    private let clock = Clock()
    private let store = MemoryStore()
    private let enforcer = RecordingEnforcer()

    private func engine() throws -> PolicyEngine {
        try PolicyEngine(accountId: "child", accountName: "Child", enforcement: .simulation,
                         store: store, enforcer: enforcer, now: { [clock] in clock.now() })
    }

    private func command(_ kind: CommandKind, _ revision: Int? = nil, _ seconds: Int? = nil,
                         accountId: String = "child", requestId: UUID = UUID()) -> Request {
        Request(type: kind, accountId: accountId, durationSeconds: seconds,
                expectedRevision: revision, requestId: requestId, sentAt: clock.now())
    }

    func testLockRetryAcrossTransportAndRestartDoesNotExtend() async throws {
        let first = try engine()
        let request = command(.lock, 0, 900)
        let reply = try await first.handle(request)
        XCTAssertNil(reply.error)
        XCTAssertEqual(reply.status.lockedUntil, clock.now().addingTimeInterval(900))
        clock.advance(30)
        let retry = try await first.handle(request)
        XCTAssertEqual(retry, reply)
        let second = try engine()
        let again = try await second.handle(request)
        XCTAssertEqual(again, reply)
        let restored = try await second.status()
        XCTAssertEqual(restored.lockedUntil, reply.status.lockedUntil)
        let reuses = enforcer.calls.filter { $0 == reply.status.lockedUntil }
        XCTAssertEqual(reuses.count, 2) // initial application, recovery application; no extra extension
    }

    func testExtendAndExpiryAndUnlock() async throws {
        let e = try engine()
        let locked = try await e.handle(command(.lock, 0, 300))
        clock.advance(120)
        let extended = try await e.handle(command(.extend, 1, 600))
        XCTAssertEqual(extended.status.lockedUntil, locked.status.lockedUntil?.addingTimeInterval(600))
        clock.advance(780)
        let expired = try await e.status()
        XCTAssertNil(expired.lockedUntil)
        XCTAssertEqual(expired.revision, 3)
        let again = try await e.handle(command(.lock, 3, 600))
        XCTAssertNotNil(again.status.lockedUntil)
        let unlock = try await e.handle(command(.unlock, 4))
        XCTAssertNil(unlock.status.lockedUntil)
        XCTAssertEqual(unlock.status.revision, 5)
    }

    func testWrongAccountStaleAndBounds() async throws {
        let e = try engine()
        let wrong = try await e.handle(command(.lock, 0, 300, accountId: "parent"))
        XCTAssertEqual(wrong.error, .unauthorized)
        let stale = try await e.handle(command(.lock, 2, 300))
        XCTAssertEqual(stale.error, .staleRevision)
        let long = try await e.handle(command(.lock, 0, 7201))
        XCTAssertEqual(long.error, .invalidDuration)
        _ = try await e.handle(command(.lock, 0, 7200))
        let extensionReply = try await e.handle(command(.extend, 1, 1))
        XCTAssertEqual(extensionReply.error, .invalidDuration)
        let doubleLock = try await e.handle(command(.lock, 1, 10))
        XCTAssertEqual(doubleLock.error, .invalidRequest)
    }

    func testConcurrentCommandsOneRevisionWins() async throws {
        let e = try engine()
        let a = command(.lock, 0, 300)
        let b = command(.lock, 0, 600)
        async let ar = e.handle(a)
        async let br = e.handle(b)
        let (firstReply, secondReply) = try await (ar, br)
        let replies = [firstReply, secondReply]
        XCTAssertEqual(replies.filter { $0.error == nil }.count, 1)
        XCTAssertEqual(replies.filter { $0.error == .staleRevision }.count, 1)
    }

    func testRequestIdCannotBeReusedWithDifferentPayload() async throws {
        let e = try engine()
        let a = command(.lock, 0, 300)
        _ = try await e.handle(a)
        let b = try await e.handle(command(.unlock, 1, requestId: a.requestId))
        XCTAssertEqual(b.error, .invalidRequest)
    }

    func testOldUnknownRequestRejectedAndResultLookup() async throws {
        let e = try engine()
        let a = command(.lock, 0, 300)
        let result = try await e.handle(a)
        let lookup = Request(type: .getCommandResult, accountId: "child",
                             resultRequestId: a.requestId, sentAt: clock.now())
        let lookupReply = try await e.handle(lookup)
        XCTAssertEqual(lookupReply.requestId, lookup.requestId)
        XCTAssertEqual(lookupReply.status, result.status)
        let old = command(.unlock, 1)
        clock.advance(301)
        let rejected = try await e.handle(old)
        XCTAssertEqual(rejected.error, .invalidRequest)
    }

    func testRejectedFutureRevisionCannotLaterBecomeValid() async throws {
        let e = try engine()
        let future = command(.lock, 1, 60)
        let rejected = try await e.handle(future)
        XCTAssertEqual(rejected.error, .staleRevision)
        _ = try await e.handle(command(.unlock, 0))
        let retry = try await e.handle(future)
        XCTAssertEqual(retry, rejected)
        let status = try await e.status()
        XCTAssertNil(status.lockedUntil)
        XCTAssertEqual(status.revision, 1)
    }

    func testExperimentalCapAndDetail() async throws {
        let e = try PolicyEngine(accountId: "child", accountName: "Child", enforcement: .experimental,
                                 store: store, enforcer: enforcer, now: { [clock] in clock.now() })
        let capabilities = try await e.handle(command(.getCapabilities))
        XCTAssertEqual(capabilities.capabilities?.maxDurationSeconds, 120)
        XCTAssertTrue(capabilities.status.detail?.contains("not verified") == true)
        let invalid = try await e.handle(command(.lock, 0, 121))
        XCTAssertEqual(invalid.error, .invalidDuration)
    }

    func testExpiredRestrictionIsRecoveredOnRestart() async throws {
        let e = try engine()
        _ = try await e.handle(command(.lock, 0, 30))
        clock.advance(40)
        let restored = try engine()
        let status = try await restored.restore()
        XCTAssertNil(status.lockedUntil)
        XCTAssertEqual(status.revision, 2)
        XCTAssertNil(enforcer.calls.last!)
    }

    func testFileStoreRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = FilePolicyStore(url: directory.appendingPathComponent("state.json"))
        let e = try PolicyEngine(accountId: "child", accountName: "Child", enforcement: .simulation, store: file, enforcer: enforcer)
        let result = try await e.handle(Request(type: .lock, accountId: "child", durationSeconds: 60, expectedRevision: 0))
        XCTAssertNil(result.error)
        let recovered = try PolicyEngine(accountId: "child", accountName: "Child", enforcement: .simulation, store: file, enforcer: enforcer)
        let reloaded = try await recovered.restore()
        XCTAssertEqual(reloaded.lockedUntil, result.status.lockedUntil)
    }
}
