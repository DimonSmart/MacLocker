import Foundation
import SwiftUI
import MacLockerCore

@MainActor
final class RemoteViewModel: ObservableObject {
    @Published private(set) var saved: RemoteSavedState?
    @Published private(set) var status: AccountStatus?
    @Published private(set) var capabilities: Capabilities?
    @Published private(set) var link: ConnectionLink = .offline
    @Published private(set) var busy = false
    @Published private(set) var lastVerifiedAt: Date?
    @Published private(set) var isDemo = false
    @Published var failure: String?
    @Published var notice: String?

    private let store: any RemoteStateStore
    private let client: RemoteClient

    init(store: any RemoteStateStore = PairingStore(), client: RemoteClient = RemoteClient()) {
        self.store = store
        self.client = client
        do { saved = try store.load() } catch { failure = error.localizedDescription }
    }

    var pairing: PairingInfo? { saved?.pairing }
    var hasPending: Bool { saved?.pending != nil }
    var isPaired: Bool { pairing != nil }
    var deviceName: String { isDemo ? "Demo Mac" : pairing?.deviceName ?? "No Mac paired" }
    var accountName: String { status?.accountName ?? pairing?.accountName ?? "Child account" }
    var maxDurationMinutes: Int {
        let safetyLimit = status?.enforcement == .experimental ? 2 : 120
        return max(1, min(safetyLimit, (capabilities?.maxDurationSeconds ?? safetyLimit * 60) / 60))
    }
    var canModify: Bool { !busy && (link != .offline) && status != nil && !hasPending }

    /// Pairing is confirmed by the authenticated GetStatus request. The QR data is
    /// still stored when the Mac is unreachable, allowing a later reconnect.
    func pair(_ text: String) async {
        guard !busy, !hasPending else { return }
        do {
            let pairing = try PairingInfo.parse(text.trimmingCharacters(in: .whitespacesAndNewlines))
            let next = RemoteSavedState(pairing: pairing, pending: nil)
            try store.save(next)
            saved = next
            isDemo = false
            status = nil
            capabilities = nil
            link = .offline
            lastVerifiedAt = nil
            failure = nil
            notice = nil
            await refresh()
        } catch { failure = error.localizedDescription }
    }

    func forget() {
        guard !busy else { return }
        do {
            try store.forget()
            saved = nil
            status = nil
            capabilities = nil
            link = .offline
            lastVerifiedAt = nil
            notice = "Pairing removed from this iPhone. Revoke the phone separately in Mac settings."
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    func enterDemo() {
        guard !busy, !hasPending else { return }
        isDemo = true
        capabilities = nil
        status = AccountStatus(accountId: "demo", accountName: "Child account", revision: 0,
                               lockedUntil: nil, enforcement: .simulation, detail: "No real Mac is connected.")
        link = .demo
        lastVerifiedAt = Date()
        failure = nil
        notice = nil
    }

    func exitDemo() {
        guard !busy else { return }
        isDemo = false
        status = nil
        capabilities = nil
        link = .offline
        lastVerifiedAt = nil
        failure = nil
        notice = nil
    }

    func refresh() async {
        guard !busy else { return }
        if isDemo { expireDemoIfNeeded(); return }
        guard let pairing else { return }
        busy = true
        defer { busy = false }
        failure = nil
        do {
            if let pending = saved?.pending {
                let request = Request(type: .getCommandResult, accountId: pairing.accountId, resultRequestId: pending.requestId)
                let (reply, currentLink) = try await client.send(request, pairing: pairing)
                link = currentLink
                // A definitive, authenticated lookup distinguishes an ambiguous
                // delivery from a known result. Never resend a mutation blindly.
                if reply.error == .notFound {
                    notice = "The previous action was not recorded by the Mac. Refreshing its current status before another action."
                } else if let error = reply.error {
                    notice = reply.message ?? "The previous action was rejected: \(error.rawValue)."
                } else {
                    notice = "The Mac confirmed the previous action."
                }
                try clearPending()
            }
            let request = Request(type: .getCapabilities, accountId: pairing.accountId)
            let (reply, currentLink) = try await client.send(request, pairing: pairing)
            apply(reply, link: currentLink)
        } catch is CancellationError {
            // Scene became inactive; leave the pending journal intact.
        } catch {
            link = .offline
            failure = error.localizedDescription
        }
    }

    func lock(minutes: Int) async { await mutate(.lock, minutes: minutes) }
    func extend(minutes: Int) async { await mutate(.extend, minutes: minutes) }
    func unlock() async { await mutate(.unlock, minutes: nil) }

    private func mutate(_ type: CommandKind, minutes: Int?) async {
        guard canModify, let current = status else { return }
        if let minutes, !(1...maxDurationMinutes).contains(minutes) {
            failure = "Choose a duration between 1 and \(maxDurationMinutes) minutes."
            return
        }
        if isDemo { simulate(type, minutes: minutes); return }
        guard let pairing, var journal = saved else { return }
        busy = true
        defer { busy = false }
        failure = nil
        notice = nil
        let request = Request(type: type, accountId: pairing.accountId, durationSeconds: minutes.map { $0 * 60 }, expectedRevision: current.revision)
        do {
            // Persist before the packet can leave the phone. A killed app or
            // lost acknowledgement can now recover the result independently.
            journal.pending = request
            try store.save(journal)
            saved = journal
        } catch {
            failure = error.localizedDescription
            return
        }
        do {
            let (reply, currentLink) = try await client.send(request, pairing: pairing)
            apply(reply, link: currentLink)
            try clearPending()
            if reply.error == nil { notice = "Mac confirmed the action." }
        } catch {
            // It is impossible to know whether the Mac committed the action if
            // both acknowledgements were lost. Do not claim that it failed.
            link = .offline
            failure = "The action was not confirmed. Reconnect to check its result.\n\(error.localizedDescription)"
        }
    }

    private func clearPending() throws {
        guard var journal = saved else { return }
        journal.pending = nil
        try store.save(journal)
        saved = journal
    }

    private func apply(_ reply: Reply, link currentLink: ConnectionLink) {
        status = reply.status
        if let available = reply.capabilities { capabilities = available }
        lastVerifiedAt = Date()
        link = currentLink
        if let error = reply.error { failure = reply.message ?? "Mac rejected the command: \(error.rawValue)." }
    }

    private func simulate(_ type: CommandKind, minutes: Int?) {
        expireDemoIfNeeded()
        guard let current = status else { return }
        let seconds = TimeInterval((minutes ?? 0) * 60)
        let now = Date()
        let until: Date?
        switch type {
        case .lock: until = now.addingTimeInterval(seconds)
        case .extend:
            let deadline = max(now, current.lockedUntil ?? now).addingTimeInterval(seconds)
            guard deadline.timeIntervalSince(now) <= 120 * 60 else {
                failure = "The remaining restriction cannot exceed 120 minutes."
                return
            }
            until = deadline
        case .unlock: until = nil
        default: return
        }
        status = AccountStatus(accountId: current.accountId, accountName: current.accountName,
                               revision: current.revision + 1, lockedUntil: until,
                               enforcement: .simulation, detail: current.detail)
        lastVerifiedAt = Date()
        failure = nil
        notice = "Simulated action — no account was changed."
    }

    private func expireDemoIfNeeded() {
        guard let current = status, let deadline = current.lockedUntil, deadline <= Date() else { return }
        status = AccountStatus(accountId: current.accountId, accountName: current.accountName,
                               revision: current.revision + 1, lockedUntil: nil,
                               enforcement: .simulation, detail: current.detail)
        lastVerifiedAt = Date()
    }
}
