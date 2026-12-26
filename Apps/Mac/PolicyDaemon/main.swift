import Foundation
import Darwin

private func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

private func serve() throws -> Never {
    try LabState.requireRoot()
    try LabState.restore()
    let config = try LabState.current()
    // A second serving daemon is not allowed. Do not remove any existing
    // path, unless it is a dead socket owned by root/the configured parent.
    var existing = stat()
    if lstat(LabIPC.path, &existing) == 0 {
        guard existing.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
              existing.st_uid == 0 || existing.st_uid == config.parent.uid
        else { throw LabIPC.Failure(reason: "Untrusted existing local socket.") }
        let probe = try LabIPC.openSocket()
        var address = try LabIPC.makeAddress()
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        let error = errno
        Darwin.close(probe)
        guard result != 0 && error == ECONNREFUSED else {
            throw LabIPC.Failure(reason: "A lab daemon may already be running. Do not start a second one.")
        }
        guard unlink(LabIPC.path) == 0 else { throw LabIPC.Failure(reason: "Could not remove stale socket.") }
    } else if errno != ENOENT {
        throw LabIPC.Failure(reason: "Could not inspect local socket.")
    }

    let listener = try LabIPC.openSocket()
    var address = try LabIPC.makeAddress()
    let oldMask = umask(0o177)
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    umask(oldMask)
    guard bound == 0 else { Darwin.close(listener); throw LabIPC.Failure(reason: "Could not bind local socket.") }
    guard chmod(LabIPC.path, 0o600) == 0, chown(LabIPC.path, config.parent.uid, 0) == 0,
          listen(listener, 8) == 0 else {
        Darwin.close(listener); unlink(LabIPC.path)
        throw LabIPC.Failure(reason: "Could not authorize local socket.")
    }
    log("Lab daemon ready; only configured parent UID is authorized. No network listener.")
    while true {
        do { try LabState.tick() }
        catch { log("Lab cleanup needs administrator attention: \(error.localizedDescription)") }
        var watched = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let event = Darwin.poll(&watched, 1, 1000)
        if event < 0 && errno == EINTR { continue }
        guard event >= 0 else { throw LabIPC.Failure(reason: "Local listener polling failed.") }
        if event == 0 { continue }

        let fd = Darwin.accept(listener, nil, nil)
        if fd < 0 { continue }
        LabIPC.configure(fd)
        var uid = uid_t.max
        var gid = gid_t.max
        if getpeereid(fd, &uid, &gid) != 0 || (uid != config.parent.uid && uid != 0) {
            Darwin.close(fd); continue
        }
        do {
            let message = try LabIPC.read(LabIPC.Message.self, from: fd)
            let result = try LabState.handle(message, caller: uid)
            try LabIPC.write(result, to: fd)
        } catch {
            try? LabIPC.write(LabIPC.Result(accepted: false, message: error.localizedDescription,
                                             accountId: nil, deadline: nil), to: fd)
        }
        Darwin.close(fd)
    }
}

private func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.isEmpty || args == ["help"] || args == ["--help"] {
        print("""
        MacLockerPolicy — experimental authentication-policy probe (not a production screen lock)
          sudo MacLockerPolicy configure <parent-short-name> maclocker-test
          sudo MacLockerPolicy serve
          sudo MacLockerPolicy status
          sudo MacLockerPolicy apply <seconds>    (1–120; daemon must be running)
          sudo MacLockerPolicy recover            (works without the daemon; also disarms)
        Only use a disposable standard lab account. Never use your real child or administrator.
        """)
        return
    }
    try LabState.requireRoot()
    switch args[0] {
    case "configure" where args.count == 3:
        try LabState.configure(parentName: args[1], childName: args[2])
        print("Armed for the disposable lab account; start the daemon before applying any policy.")
    case "serve" where args.count == 1: try serve()
    case "status" where args.count == 1:
        try LabState.tick()
        let config = try LabState.current()
        print("Lab armed: \(config.armed); configured account: \(config.child.name); deadline: \(config.deadline?.description ?? "none")")
        print("MacLocker policy count: \(try PolicyDirectory.ownPolicies(config.child).count); no screen-lock claim.")
    case "apply" where args.count == 2:
        guard let seconds = Int(args[1]), (1...120).contains(seconds) else {
            throw LabIPC.Failure(reason: "Use a bounded lab interval of 1–120 seconds.")
        }
        let config = try LabState.current()
        let reply = try LabIPC.send(.init(action: .setDeadline, accountId: config.child.guid,
                                         until: Date().addingTimeInterval(Double(seconds))))
        print(reply.message)
    case "recover" where args.count == 1:
        try LabState.recover()
        print("MacLocker policy removed; lab disarmed. The app cannot rearm it.")
    default:
        throw LabIPC.Failure(reason: "Unknown arguments; use MacLockerPolicy help.")
    }
}

umask(0o077)
do { try run() }
catch { log("MacLockerPolicy: \(error.localizedDescription)"); exit(1) }
