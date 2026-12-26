// A standalone, local-only experiment. Not part of either app or any daemon.
// By default it only reads process/session/permission state. The optional
// --try-lock path can only post the documented Lock Screen keyboard shortcut
// from the active, disposable, non-admin test account, with an interactive prompt.
#if os(macOS)
import ApplicationServices
import Carbon
import CoreGraphics
import Darwin
import Foundation
import SystemConfiguration

func isDisposableConsole() -> Bool {
    var consoleUID: uid_t = 0
    var consoleGID: gid_t = 0
    guard let consoleName = SCDynamicStoreCopyConsoleUser(nil, &consoleUID, &consoleGID) else { return false }
    let uid = getuid()
    return uid >= 501 && uid == geteuid() && uid == consoleUID && (consoleName as String) == "maclocker-test" && NSUserName() == "maclocker-test"
}

func isStandardUser() -> Bool {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/bin/id")
    command.arguments = ["-Gn"]
    let pipe = Pipe()
    command.standardOutput = pipe
    command.standardError = FileHandle.nullDevice
    do { try command.run() } catch { return false }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    command.waitUntilExit()
    guard command.terminationStatus == 0, let result = String(data: data, encoding: .utf8), !result.isEmpty else { return false }
    return !result.split(whereSeparator: { $0.isWhitespace }).contains("admin")
}

let arguments = Array(CommandLine.arguments.dropFirst())
if !arguments.isEmpty && arguments != ["--try-lock"] {
    print("Usage: SessionLockProbe [--try-lock]")
    exit(64)
}
print("Current process is the disposable active console: \(isDisposableConsole())")
print("Accessibility trusted: \(AXIsProcessTrusted())")
print("Quartz event posting access: \(CGPreflightPostEventAccess())")
print("These observations do not prove that the Lock Screen can be activated or authentication blocked.")

// The read-only path never posts events or asks for new privileges.
guard arguments == ["--try-lock"] else { exit(0) }
guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
      isDisposableConsole(), isStandardUser(), CGPreflightPostEventAccess() else {
    print("Refused: run interactively from the active standard maclocker-test GUI account without sudo, with existing event-posting access.")
    exit(77)
}
print("Save all work. Confirm the parent account is accessible, no actual directory restriction is active, and no one else is switching sessions.")
print("Type LOCK TEST SCREEN to try the normal Control-Command-Q shortcut once. This does not change account policy.")
guard readLine() == "LOCK TEST SCREEN", isDisposableConsole(), isStandardUser(), CGPreflightPostEventAccess() else {
    print("Cancelled or session/permission changed; no event posted.")
    exit(77)
}
let source = CGEventSource(stateID: .combinedSessionState)
guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: true),
      let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: false),
      isDisposableConsole() else {
    print("Could not prepare shortcut or active console changed; no event posted.")
    exit(69)
}
let modifiers: CGEventFlags = [.maskControl, .maskCommand]
keyDown.flags = modifiers
keyUp.flags = modifiers
// Send only within the session's event stream; no HID-level tap or root execution.
keyDown.post(tap: .cgSessionEventTap)
keyUp.post(tap: .cgSessionEventTap)
print("Posted one shortcut; visually verify the Lock Screen and a normal password unlock. This is not a verified lock result.")
#else
print("SessionLockProbe requires macOS and the Apple SDK.")
#endif
