import Foundation
import OpenDirectory

struct LocalAccount: Identifiable, Hashable {
    let id: String
    let name: String
    let shortName: String
    let uid: UInt32

    static let demo = LocalAccount(id: "simulation-account", name: "Demo child", shortName: "simulation", uid: 0)
}

/// Enumerate local—not network or cached directory—users, and fail closed
/// when group membership cannot be determined. MacLocker never targets an
/// administrator even in the lab configuration.
enum LocalAccounts {
    static func isAdmin(shortName: String) throws -> Bool {
        let output = try run("/usr/bin/id", ["-Gn", shortName])
        let groups = output.split(whereSeparator: { $0.isWhitespace })
        guard !groups.isEmpty else { throw DirectoryError.invalidAccount }
        return groups.contains("admin")
    }

    static func list() throws -> [LocalAccount] {
        let output = try run("/usr/bin/dscl", [".", "-list", "/Users", "UniqueID"])
        let node = try ODNode(session: ODSession.default(), name: "/Local/Default")
        var accounts: [LocalAccount] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, let uid = UInt32(parts[1]), uid >= 501, uid < 65_000 else { continue }
            let shortName = String(parts[0])
            guard !shortName.hasPrefix("_"), shortName != "Guest", shortName != "guest",
                  shortName != NSUserName(), !(try isAdmin(shortName: shortName)) else { continue }
            let record = try node.record(withRecordType: kODRecordTypeUsers, name: shortName, attributes: nil)
            let guid = try record.values(forAttribute: kODAttributeTypeGUID).first as? String
            guard let guid, UUID(uuidString: guid) != nil else { continue }
            let display = (try? record.values(forAttribute: kODAttributeTypeFullName).first as? String) ?? shortName
            accounts.append(LocalAccount(id: guid, name: display, shortName: shortName, uid: uid))
        }
        return accounts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let text = String(data: bytes, encoding: .utf8) else {
            throw DirectoryError.invalidAccount
        }
        return text
    }

    private enum DirectoryError: LocalizedError {
        case invalidAccount
        var errorDescription: String? { "The local account or its group membership could not be verified." }
    }
}
