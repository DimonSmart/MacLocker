import Foundation
import Darwin

/// A deliberately small, local-only interface to an optional privileged lab
/// service. The real system action is not available until explicitly configured.
enum LabIPC {
    static let path = "/var/run/com.dimonsmart.maclocker.lab.sock"
    private static let maxMessage = 8192

    struct Message: Codable, Sendable {
        enum Action: String, Codable, Sendable { case status, setDeadline }
        let action: Action
        let accountId: String
        let until: Date?
    }

    struct Result: Codable, Sendable {
        let accepted: Bool
        let message: String
        let accountId: String?
        let deadline: Date?
    }

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func send(_ message: Message) throws -> Result {
        let fd = try openSocket()
        defer { Darwin.close(fd) }
        var address = try makeAddress()
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw Failure(reason: "Lab helper is unavailable; run the explicit setup experiment first.") }
        var peerUid = uid_t.max
        var peerGid = gid_t.max
        guard getpeereid(fd, &peerUid, &peerGid) == 0, peerUid == 0 else {
            throw Failure(reason: "The local helper is not running as root; refusing to send.")
        }
        configure(fd)
        try write(message, to: fd)
        let result = try read(Result.self, from: fd)
        guard result.accepted else { throw Failure(reason: result.message) }
        return result
    }

    static func openSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure(reason: "Could not open a local Unix socket.") }
        configure(fd)
        return fd
    }

    static func makeAddress() throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw Failure(reason: "Unix socket path too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            for (index, byte) in bytes.enumerated() { target[index] = UInt8(bitPattern: byte) }
        }
        return address
    }

    static func configure(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    static func write<T: Encodable>(_ value: T, to fd: Int32) throws {
        var bytes = try JSONEncoder().encode(value)
        guard bytes.count < maxMessage else { throw Failure(reason: "IPC message too large") }
        bytes.append(0x0A)
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let sent = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { throw Failure(reason: "IPC write failed") }
                offset += sent
            }
        }
    }

    static func read<T: Decodable>(_ type: T.Type, from fd: Int32) throws -> T {
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 1024)
        while data.count < maxMessage {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Failure(reason: "IPC read timed out or disconnected") }
            data.append(contentsOf: bytes.prefix(count))
            if let end = data.firstIndex(of: 0x0A) {
                guard end < maxMessage, end == data.count - 1 else { throw Failure(reason: "Invalid IPC message") }
                return try JSONDecoder().decode(type, from: Data(data.prefix(end)))
            }
        }
        throw Failure(reason: "IPC message too large")
    }
}
