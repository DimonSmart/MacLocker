import Foundation
import OpenDirectory

private let policyIdentifier = "com.dimonsmart.maclocker.lab.expiry"
private let deadlineParameter = "macLockerLabUnlockAfter"

/// The daemon manipulates exactly one uniquely identified account policy.
/// It never changes authentication authority, passwords, groups or unrelated policies.
enum PolicyDirectory {
    struct Identity: Codable, Equatable {
        let name: String
        let uid: UInt32
        let guid: String
    }
    private static func localNode() throws -> ODNode {
        try ODNode(session: ODSession.default(), name: "/Local/Default")
    }
    private static func record(_ identity: Identity) throws -> ODRecord {
        let current = try lookup(identity.name)
        guard current == identity else { throw LabIPC.Failure(reason: "Account identity has changed; refusing system action.") }
        return try localNode().record(withRecordType: kODRecordTypeUsers, name: identity.name, attributes: nil)
    }
    static func lookup(_ name: String) throws -> Identity {
        guard !name.isEmpty, name.utf8.count <= 64,
              name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                                   (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              !name.hasPrefix("_") else { throw LabIPC.Failure(reason: "Invalid local short account name.") }
        let record = try localNode().record(withRecordType: kODRecordTypeUsers, name: name, attributes: nil)
        let guid = try record.values(forAttribute: kODAttributeTypeGUID).first as? String
        let uidString = try record.values(forAttribute: kODAttributeTypeUniqueID).first as? String
        guard let guid, UUID(uuidString: guid) != nil, let uidString, let uid = UInt32(uidString),
              uid >= 501, uid < 65000 else { throw LabIPC.Failure(reason: "Not a regular local account.") }
        return .init(name: name, uid: uid, guid: guid)
    }
    static func isAdmin(_ name: String) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/id")
        process.arguments = ["-Gn", name]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw LabIPC.Failure(reason: "Could not verify local group membership.")
        }
        return text.split(whereSeparator: { $0.isWhitespace }).contains("admin")
    }

    static func validate(parent: Identity, child: Identity) throws {
        guard child.name == "maclocker-test", parent != child, parent.uid != child.uid,
              try lookup(parent.name) == parent, try lookup(child.name) == child,
              try isAdmin(parent.name), !(try isAdmin(child.name)) else {
            throw LabIPC.Failure(reason: "Only a separately enrolled standard maclocker-test account is allowed.")
        }
    }

    static func policies(_ identity: Identity) throws -> [[AnyHashable: Any]] {
        let policies = try record(identity).accountPolicies()
        guard let value = policies[kODPolicyCategoryAuthentication] else { return [] }
        guard let authentication = value as? [[AnyHashable: Any]] else {
            throw LabIPC.Failure(reason: "Unexpected authentication-policy representation.")
        }
        return authentication
    }

    static func ownPolicies(_ identity: Identity) throws -> [[AnyHashable: Any]] {
        try policies(identity).filter { $0[kODPolicyKeyIdentifier] as? String == policyIdentifier }
    }

    static func requireAuthenticationAllowed(_ identity: Identity) throws {
        try record(identity).authenticationAllowed()
    }

    private static func requireAuthenticationDenied(_ identity: Identity) throws {
        do { try requireAuthenticationAllowed(identity) }
        catch let error as NSError {
            // These are explicit authentication denials, not network/record/permission failures.
            let expected = [kODErrorCredentialsAccountDisabled, kODErrorCredentialsAccountExpired,
                            kODErrorCredentialsAccountInactive, kODErrorCredentialsInvalidLogonHours]
            if error.domain == ODFrameworkErrorDomain && expected.contains(where: { Int($0.rawValue) == error.code }) { return }
            throw error
        }
        throw LabIPC.Failure(reason: "OpenDirectory still reports that authentication is allowed; removing experimental policy.")
    }

    static func remove(_ identity: Identity) throws {
        let rec = try record(identity)
        let existing = try ownPolicies(identity)
        guard !existing.isEmpty else { return }
        for policy in existing {
            try rec.removeAccountPolicy(policy, fromCategory: kODPolicyCategoryAuthentication)
        }
        try rec.synchronize()
        guard try ownPolicies(identity).isEmpty else {
            throw LabIPC.Failure(reason: "Could not verify removal of MacLocker's own policy.")
        }
    }

    static func apply(_ identity: Identity, until: Date) throws {
        guard identity.name == "maclocker-test", !(try isAdmin(identity.name)) else {
            throw LabIPC.Failure(reason: "Refusing to restrict a privileged or non-lab account.")
        }
        let rec = try record(identity)
        let epoch = until.timeIntervalSince1970
        guard epoch.isFinite, (0...120).contains(until.timeIntervalSinceNow) else {
            throw LabIPC.Failure(reason: "Lab deadlines are limited to 120 seconds.")
        }
        // Confirm exact matching policy when restoring a successful command.
        let existing = try ownPolicies(identity)
        if existing.count == 1,
           let parameters = existing.first?[kODPolicyKeyParameters] as? [String: Any],
           let storedDeadline = parameters[deadlineParameter] as? NSNumber,
           storedDeadline.doubleValue == epoch {
            try requireAuthenticationDenied(identity)
            return
        }
        try remove(identity)
        let policy: [AnyHashable: Any] = [
            kODPolicyKeyIdentifier: policyIdentifier,
            kODPolicyKeyContent: "policyAttributeCurrentTime >= \(deadlineParameter)",
            kODPolicyKeyParameters: [deadlineParameter: epoch]
        ]
        do {
            try rec.addAccountPolicy(policy, toCategory: kODPolicyCategoryAuthentication)
            try rec.synchronize()
            guard try ownPolicies(identity).count == 1 else {
                throw LabIPC.Failure(reason: "Policy was not verified after adding.")
            }
            try requireAuthenticationDenied(identity)
        } catch {
            // Prefer a failed experiment to a potentially stranded account.
            try? remove(identity)
            throw error
        }
    }
}
