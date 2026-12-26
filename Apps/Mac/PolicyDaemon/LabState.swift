import Foundation
import Darwin

/// Root-owned directory and state, deliberately separate from the parent's
/// application preferences. All CLI/watchdog/socket state changes use the same
/// advisory lock.
enum LabState {
    struct Configuration: Codable {
        let parent: PolicyDirectory.Identity
        let child: PolicyDirectory.Identity
        var armed: Bool
        var deadline: Date?
    }
    private static let directory = URL(fileURLWithPath: "/Library/Application Support/MacLockerLab", isDirectory: true)
    private static let file = directory.appendingPathComponent("config.json")
    private static let lockFile = directory.appendingPathComponent("lock")

    static func requireRoot() throws {
        guard geteuid() == 0 else { throw LabIPC.Failure(reason: "This operation requires a local administrator via sudo.") }
    }

    private static func ensureDirectory() throws {
        try requireRoot()
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST {
            throw LabIPC.Failure(reason: "Could not create root-only lab directory.")
        }
        var info = stat()
        guard lstat(directory.path, &info) == 0,
              info.st_uid == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_mode & 0o077 == 0 else {
            throw LabIPC.Failure(reason: "Lab directory must be root-owned, non-symlink, and mode 0700.")
        }
    }

    static func transaction<T>(_ block: () throws -> T) throws -> T {
        try ensureDirectory()
        let fd = open(lockFile.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw LabIPC.Failure(reason: "Could not open the root state lock.") }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_mode & 0o077 == 0, flock(fd, LOCK_EX) == 0 else {
            throw LabIPC.Failure(reason: "Untrusted state lock.")
        }
        defer { flock(fd, LOCK_UN) }
        return try block()
    }

    static func read() throws -> Configuration {
        var info = stat()
        guard lstat(file.path, &info) == 0,
              info.st_uid == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_mode & 0o077 == 0 else {
            throw LabIPC.Failure(reason: "No trusted configuration. Run configure first.")
        }
        return try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: file))
    }

    static func save(_ config: Configuration) throws {
        try JSONEncoder().encode(config).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func configure(parentName: String, childName: String) throws {
        try transaction {
            let parent = try PolicyDirectory.lookup(parentName)
            let child = try PolicyDirectory.lookup(childName)
            try PolicyDirectory.validate(parent: parent, child: child)
            var info = stat()
            if lstat(file.path, &info) == 0 {
                let previous = try read()
                guard previous.parent == parent, previous.child == child, previous.deadline == nil else {
                    throw LabIPC.Failure(reason: "Recover the existing configuration first. Rebinding identities is not automatic.")
                }
            } else if errno != ENOENT { throw LabIPC.Failure(reason: "Could not inspect root configuration.") }
            // Preflight must show the unmodified lab account is not already
            // blocked by an old MacLocker policy.
            guard try PolicyDirectory.ownPolicies(child).isEmpty else {
                throw LabIPC.Failure(reason: "MacLocker policy exists; recover before arming.")
            }
            try PolicyDirectory.requireAuthenticationAllowed(child)
            try save(.init(parent: parent, child: child, armed: true, deadline: nil))
        }
    }

    static func recover() throws {
        try transaction {
            var config = try read()
            config.armed = false
            // Disarm before removal: an app restart cannot silently reapply a
            // previous deadline after the administrator has asked for recovery.
            try save(config)
            try PolicyDirectory.remove(config.child)
            config.deadline = nil
            try save(config)
            try PolicyDirectory.requireAuthenticationAllowed(config.child)
        }
    }

    static func tick() throws {
        try transaction {
            var config = try read()
            if !config.armed || (config.deadline.map { $0 <= Date() } ?? false) {
                try PolicyDirectory.remove(config.child)
                if config.deadline != nil {
                    config.deadline = nil
                    try save(config)
                }
            }
        }
    }

    static func handle(_ message: LabIPC.Message, caller: uid_t) throws -> LabIPC.Result {
        try transaction {
            var config = try read()
            guard caller == config.parent.uid || caller == 0,
                  message.accountId == config.child.guid else {
                throw LabIPC.Failure(reason: "Local caller or target not authorized.")
            }
            try PolicyDirectory.validate(parent: config.parent, child: config.child)
            if let deadline = config.deadline, deadline <= Date() {
                try PolicyDirectory.remove(config.child)
                config.deadline = nil
                try save(config)
            }
            guard config.armed else { throw LabIPC.Failure(reason: "Lab disarmed; a local administrator must explicitly configure it again.") }
            switch message.action {
            case .status:
                return .init(accepted: true, message: "Authentication-policy lab only; screen lock not verified.",
                             accountId: config.child.guid, deadline: config.deadline)
            case .setDeadline:
                let requested = message.until
                if let requested, requested > Date() {
                    guard requested.timeIntervalSinceNow <= 120 else {
                        throw LabIPC.Failure(reason: "Lab restrictions are limited to 120 seconds.")
                    }
                }
                let deadline = requested.flatMap { $0 > Date() ? $0 : nil }
                let before = config.deadline
                config.deadline = deadline
                try save(config)
                do {
                    if let deadline { try PolicyDirectory.apply(config.child, until: deadline) }
                    else { try PolicyDirectory.remove(config.child) }
                } catch {
                    // Fail open for failed lock and explicit unlock. Preserve
                    // the earlier bounded deadline only if we can reapply it.
                    config.deadline = (deadline != nil ? before : nil)
                    try save(config)
                    if let old = config.deadline, old > Date() {
                        do { try PolicyDirectory.apply(config.child, until: old) }
                        catch {
                            config.armed = false
                            config.deadline = nil
                            try save(config)
                            try PolicyDirectory.remove(config.child)
                        }
                    } else { try PolicyDirectory.remove(config.child) }
                    throw error
                }
                return .init(accepted: true, message: deadline == nil ? "Lab policy removed" : "Timed authentication policy added; manually lock the test session.",
                             accountId: config.child.guid, deadline: deadline)
            }
        }
    }

    static func current() throws -> Configuration { try transaction { try read() } }

    /// Reconcile root journal after a crash. A stale/unsafe configuration is
    /// disarmed and its own policy removed rather than applying a fresh lock.
    static func restore() throws {
        try transaction {
            var config = try read()
            guard config.armed, let deadline = config.deadline, deadline > Date() else {
                try PolicyDirectory.remove(config.child)
                config.deadline = nil
                try save(config)
                return
            }
            do {
                try PolicyDirectory.validate(parent: config.parent, child: config.child)
                try PolicyDirectory.apply(config.child, until: deadline)
            } catch {
                config.deadline = nil
                config.armed = false
                try save(config)
                try PolicyDirectory.remove(config.child)
                throw error
            }
        }
    }
}
