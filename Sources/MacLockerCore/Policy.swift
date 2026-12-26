import Foundation

public struct CommandReceipt: Codable, Sendable {
    let request: Request
    let reply: Reply
}

public struct PolicySnapshot: Codable, Sendable {
    public let accountId: String
    public var revision: Int
    public var lockedUntil: Date?
    var receipts: [CommandReceipt]

    public init(accountId: String, revision: Int = 0, lockedUntil: Date? = nil) {
        self.accountId = accountId
        self.revision = revision
        self.lockedUntil = lockedUntil
        receipts = []
    }
}

public protocol PolicyStore: Sendable {
    func load() throws -> PolicySnapshot?
    func save(_ snapshot: PolicySnapshot) throws
}

public protocol PolicyEnforcer: Sendable {
    /// Set an absolute deadline, not a duration. Repeated calls must be idempotent.
    /// Must have its own safe expiry/recovery strategy in experimental enforcement mode.
    func setRestriction(accountId: String, until: Date?) throws
}

public struct SimulationEnforcer: PolicyEnforcer {
    public init() {}
    public func setRestriction(accountId: String, until: Date?) throws {}
}

public struct FilePolicyStore: PolicyStore {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> PolicySnapshot? {
        do { return try JSONDecoder().decode(PolicySnapshot.self, from: Data(contentsOf: url)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
    }

    public func save(_ snapshot: PolicySnapshot) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public enum PolicyFailure: Error { case wrongAccount, invalidState, recoveryRequired }

/// Sole serialized authority for command validation, deadlines, revisions and retries.
/// The enforcer takes absolute deadlines and never extends a lock on retry.
public actor PolicyEngine {
    public static let maxDurationSeconds = 120 * 60
    public static let requestWindow: TimeInterval = 5 * 60
    private let accountId: String
    private let accountName: String
    private let enforcement: EnforcementMode
    private let store: any PolicyStore
    private let enforcer: any PolicyEnforcer
    private var durationLimit: Int { enforcement == .experimental ? 120 : Self.maxDurationSeconds }
    private let now: @Sendable () -> Date
    private var state: PolicySnapshot
    private var restored = false

    public init(accountId: String, accountName: String, enforcement: EnforcementMode,
                store: any PolicyStore, enforcer: any PolicyEnforcer,
                now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.accountId = accountId
        self.accountName = accountName
        self.enforcement = enforcement
        self.store = store
        self.enforcer = enforcer
        self.now = now
        let saved = try store.load() ?? PolicySnapshot(accountId: accountId)
        guard saved.accountId == accountId else { throw PolicyFailure.wrongAccount }
        guard saved.revision >= 0, saved.revision < Int.max,
              saved.receipts.count <= 1024 else { throw PolicyFailure.invalidState }
        self.state = saved
    }

    public func restore() throws -> AccountStatus {
        if !restored {
            // Recover from a crash between journal persistence and application.
            try expireIfNeeded()
            try enforcer.setRestriction(accountId: accountId, until: state.lockedUntil)
            restored = true
        }
        return try status()
    }

    public func status() throws -> AccountStatus {
        if !restored { return try restore() }
        try expireIfNeeded()
        return view()
    }

    public func handle(_ request: Request) throws -> Reply {
        _ = try status()
        let current = now()
        func fail(_ error: CommandError, _ detail: String) -> Reply {
            Reply(requestId: request.requestId, status: view(), error: error, message: detail)
        }
        guard request.protocolVersion == 1, request.accountId == accountId else {
            return fail(.unauthorized, "Wrong account or protocol")
        }
        // Check the original request, not just its UUID; cross-transport retries reuse both.
        if let prior = state.receipts.first(where: { $0.request.requestId == request.requestId }) {
            guard prior.request == request else { return fail(.invalidRequest, "Request ID already used") }
            return prior.reply
        }
        guard abs(current.timeIntervalSince(request.sentAt)) <= Self.requestWindow else {
            return fail(.invalidRequest, "Expired request")
        }
        switch request.type {
        case .getCapabilities:
            return Reply(requestId: request.requestId, status: view(), capabilities: Capabilities(maxDurationSeconds: durationLimit))
        case .getStatus:
            return Reply(requestId: request.requestId, status: view())
        case .getCommandResult:
            guard let id = request.resultRequestId,
                  let receipt = state.receipts.first(where: { $0.request.requestId == id }) else {
                return fail(.notFound, "No retained command result")
            }
            return Reply(requestId: request.requestId, status: receipt.reply.status,
                         error: receipt.reply.error, message: receipt.reply.message)
        case .lock, .extend, .unlock:
            guard request.expectedRevision == state.revision else {
                return try recordFailure(request, error: .staleRevision, message: "Refresh status before issuing a new command", at: current)
            }
            let deadline: Date?
            if request.type == .unlock {
                deadline = nil
            } else {
                guard let duration = request.durationSeconds, (1...durationLimit).contains(duration) else {
                    return try recordFailure(request, error: .invalidDuration, message: "Duration must be between 1 and \(durationLimit) seconds", at: current)
                }
                if request.type == .extend {
                    guard let prior = state.lockedUntil, prior > current else {
                        return try recordFailure(request, error: .invalidRequest, message: "There is no active restriction to extend", at: current)
                    }
                    let extended = prior.addingTimeInterval(Double(duration))
                    guard extended.timeIntervalSince(current) <= Double(durationLimit) else {
                        return try recordFailure(request, error: .invalidDuration, message: "Total remaining time cannot exceed \(durationLimit) seconds", at: current)
                    }
                    deadline = extended
                } else {
                    // A second new Lock must not shorten or reset an existing restriction silently.
                    guard state.lockedUntil == nil else {
                        return try recordFailure(request, error: .invalidRequest, message: "Use Extend or Unlock for an active restriction", at: current)
                    }
                    deadline = current.addingTimeInterval(Double(duration))
                }
            }

            let before = state
            guard before.revision < Int.max - 1 else { throw PolicyFailure.invalidState }
            var next = before
            next.revision += 1
            next.lockedUntil = deadline
            let response = Reply(requestId: request.requestId, status: view(next))
            appendReceipt(CommandReceipt(request: request, reply: response), to: &next, at: current)
            // Persist first. If the process dies after this write, restore() reconciles the
            // absolute deadline. Repeated commands will not increase it.
            try store.save(next)
            state = next
            do {
                try enforcer.setRestriction(accountId: accountId, until: deadline)
                return response
            } catch {
                restored = false
                // Fail open for an attempted new lock; preserve the previous bounded deadline
                // for a failed extension. Explicit unlock is never silently undone.
                let recoveryDeadline = request.type == .unlock ? nil : before.lockedUntil
                let failure = Reply(requestId: request.requestId,
                                    status: AccountStatus(accountId: accountId, accountName: accountName,
                                                          revision: next.revision, lockedUntil: recoveryDeadline,
                                                          enforcement: enforcement, detail: "Enforcement failed; check Mac"),
                                    error: .enforcementFailed,
                                    message: "Mac could not confirm the requested system action")
                next.lockedUntil = recoveryDeadline
                next.receipts.removeLast()
                next.receipts.append(CommandReceipt(request: request, reply: failure))
                // If this cannot be saved/reconciled, do not report success.
                try store.save(next)
                state = next
                do { try enforcer.setRestriction(accountId: accountId, until: recoveryDeadline) }
                catch { throw PolicyFailure.recoveryRequired }
                restored = true
                return failure
            }
        }
    }

    private func appendReceipt(_ receipt: CommandReceipt, to snapshot: inout PolicySnapshot, at time: Date) {
        snapshot.receipts.removeAll { time.timeIntervalSince($0.request.sentAt) > 24 * 3600 }
        if snapshot.receipts.count >= 1024 { snapshot.receipts.removeFirst(snapshot.receipts.count - 1023) }
        snapshot.receipts.append(receipt)
    }

    private func recordFailure(_ request: Request, error: CommandError, message: String, at time: Date) throws -> Reply {
        let reply = Reply(requestId: request.requestId, status: view(), error: error, message: message)
        var next = state
        appendReceipt(CommandReceipt(request: request, reply: reply), to: &next, at: time)
        try store.save(next)
        state = next
        return reply
    }

    private func expireIfNeeded() throws {
        guard let deadline = state.lockedUntil, deadline <= now() else { return }
        guard state.revision < Int.max - 1 else { throw PolicyFailure.invalidState }
        var next = state
        next.lockedUntil = nil
        next.revision += 1
        try store.save(next)
        state = next
        do { try enforcer.setRestriction(accountId: accountId, until: nil) }
        catch { restored = false; throw PolicyFailure.recoveryRequired }
    }

    private func view(_ snapshot: PolicySnapshot? = nil) -> AccountStatus {
        let value = snapshot ?? state
        return AccountStatus(accountId: accountId, accountName: accountName,
                             revision: value.revision, lockedUntil: value.lockedUntil,
                             enforcement: enforcement,
                             detail: enforcement == .simulation ? "Simulation — macOS login is unchanged" : "Authentication-policy lab; graphical session locking is not verified")
    }
}
