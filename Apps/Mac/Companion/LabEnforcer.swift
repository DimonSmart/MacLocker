import Foundation
import MacLockerCore

/// Available only for the disposable-account, explicitly armed hardware lab.
/// This exercises authentication policy; it does NOT guarantee locking an
/// already-active graphical session.
struct LabEnforcer: PolicyEnforcer {
    func setRestriction(accountId: String, until: Date?) throws {
        _ = try LabIPC.send(.init(action: .setDeadline, accountId: accountId, until: until))
    }
}
