import Foundation
import AppKit
import SwiftUI
import CoreImage.CIFilterBuiltins
import ServiceManagement
import MacLockerCore

@MainActor
final class MacModel: ObservableObject {
    @Published var accounts: [LocalAccount] = [.demo]
    @Published var selection = LocalAccount.demo.id
    @Published var selectedMode: EnforcementMode = .simulation
    @Published private(set) var activeAccount: LocalAccount?
    @Published private(set) var activeMode: EnforcementMode = .simulation
    @Published private(set) var status: AccountStatus?
    @Published private(set) var peers: [HostCredential] = []
    @Published private(set) var invitation: PairingInfo?
    @Published private(set) var qrImage: NSImage?
    @Published private(set) var wifiState = "Stopped"
    @Published private(set) var bleState = "Stopped"
    @Published private(set) var notice: String?
    @Published private(set) var busy = false
    @Published private(set) var admin = false
    @Published private(set) var labAvailable = false
    @Published private(set) var now = Date()
    @Published private(set) var loginItemEnabled = false

    private var engine: PolicyEngine?
    private var router: PairingRouter?
    private var wifi: WiFiHost?
    private var ble: BluetoothHost?
    private var ticker: Task<Void, Never>?
    private var generation = UUID()
    private var started = false
    private var refreshing = false

    var canPair: Bool { router != nil && status != nil && !busy }
    var isRestricted: Bool { status?.lockedUntil.map { $0 > now } ?? false }
    var maxMinutes: Int { activeMode == .experimental ? 2 : 120 }
    var remainingSeconds: Int {
        guard let deadline = status?.lockedUntil else { return 0 }
        return max(0, Int(ceil(deadline.timeIntervalSince(now))))
    }

    func start() async {
        guard !started else { return }
        started = true
        do {
            admin = try LocalAccounts.isAdmin(shortName: NSUserName())
            if admin { accounts = [.demo] + (try LocalAccounts.list()) }
            else { notice = "Run from the parent's administrator account to enumerate local accounts. Demo is still available." }
        } catch { notice = "Local account verification failed: \(error.localizedDescription)" }

        let saved = UserDefaults.standard.string(forKey: "lastSimulationAccount")
        if let saved, accounts.contains(where: { $0.id == saved }) { selection = saved }
        // Never arm a real restriction automatically on startup.
        selectedMode = .simulation
        await applySelection()
        updateServiceStatus()

        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.now = Date()
                await self.refresh()
            }
        }
    }

    func applySelection() async {
        guard !busy, let account = accounts.first(where: { $0.id == selection }) else { return }
        guard selectedMode == .simulation || (admin && account.shortName == "maclocker-test") else {
            notice = "Experimental mode is limited to the separately configured maclocker-test account."; return
        }
        if activeAccount == account, activeMode == selectedMode, router != nil {
            await refresh(); return
        }
        busy = true
        defer { busy = false }
        let previous = router
        await previous?.setActive(false)
        do {
            if let engine {
                let current = try await engine.status()
                guard current.lockedUntil == nil else {
                    throw ModelError(reason: "Unlock the current account before changing the target or operating mode.")
                }
            }
            if activeMode == .experimental, status == nil {
                throw ModelError(reason: "Experimental state is unknown. Use the independent administrator recovery procedure before restarting the app.")
            }
            let desired = selectedMode
            let identity = identityFor(account: account, mode: desired)
            let base = try supportDirectory()
            let file = base.appendingPathComponent("policy-\(identity.uuidString).json")
            let enforcer: any PolicyEnforcer
            if desired == .experimental {
                let actual = try LabIPC.send(.init(action: .status, accountId: account.id, until: nil))
                guard actual.deadline == nil else {
                    throw ModelError(reason: "The lab still has an active restriction. Wait for expiry or run the recovery CLI before entering a new experiment.")
                }
                enforcer = LabEnforcer()
            } else { enforcer = SimulationEnforcer() }

            let nextEngine = try PolicyEngine(accountId: account.id, accountName: account.name,
                enforcement: desired, store: FilePolicyStore(url: file), enforcer: enforcer)
            let current = try await nextEngine.restore()
            let nextRouter = try PairingRouter(deviceId: identity,
                deviceName: Host.current().localizedName ?? "My Mac",
                accountId: account.id, accountName: account.name, engine: nextEngine, experimental: desired == .experimental) { [weak self] in
                    Task { @MainActor in await self?.refresh() }
                }

            wifi?.stop()
            ble?.stop()
            generation = UUID()
            let activeGeneration = generation
            let handler: HostPacketHandler = { bytes in await nextRouter.process(bytes) }
            let nextWiFi = WiFiHost(name: identity.uuidString, handle: handler) { [weak self] value in
                Task { @MainActor in
                    guard self?.generation == activeGeneration else { return }
                    self?.wifiState = value
                }
            }
            let nextBLE = BluetoothHost(name: identity.uuidString, handle: handler) { [weak self] value in
                Task { @MainActor in
                    guard self?.generation == activeGeneration else { return }
                    self?.bleState = value
                }
            }
            engine = nextEngine
            router = nextRouter
            wifi = nextWiFi
            ble = nextBLE
            status = current
            activeAccount = account
            activeMode = desired
            invitation = nil
            qrImage = nil
            peers = await nextRouter.paired()
            wifiState = "Starting…"
            bleState = "Starting…"
            nextWiFi.start()
            nextBLE.start()
            if desired == .simulation {
                UserDefaults.standard.set(account.id, forKey: "lastSimulationAccount")
            }
            notice = nil
        } catch {
            await previous?.setActive(true)
            notice = error.localizedDescription
        }
    }

    func refresh() async {
        guard !refreshing, !busy, let engine, let router else { return }
        refreshing = true
        defer { refreshing = false }
        let activeGeneration = generation
        do {
            let current = try await engine.status()
            guard generation == activeGeneration else { return }
            if activeMode == .experimental {
                // A failed/disarmed root helper means state is unknown; never
                // present the local in-memory countdown as proof of enforcement.
                let accountId = current.accountId
                let actual = try await Task.detached {
                    try LabIPC.send(.init(action: .status, accountId: accountId, until: nil))
                }.value
                if current.lockedUntil != actual.deadline {
                    throw ModelError(reason: "The lab helper and local state disagree. Recover using the administrator CLI.")
                }
            }
            guard generation == activeGeneration else { return }
            status = current
            peers = await router.paired()
            let latestInvite = await router.activeInvite()
            if latestInvite == nil {
                invitation = nil
                qrImage = nil
            }
        } catch {
            guard generation == activeGeneration else { return }
            status = nil
            notice = "Status unavailable: \(error.localizedDescription)"
        }
    }

    func makeInvitation() async {
        guard let router, canPair else { return }
        let info = await router.invite()
        do {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(try info.qrString().utf8)
            filter.correctionLevel = "M"
            guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else {
                throw ModelError(reason: "Could not create pairing QR.")
            }
            let context = CIContext()
            guard let image = context.createCGImage(output, from: output.extent) else {
                throw ModelError(reason: "Could not render pairing QR.")
            }
            invitation = info
            qrImage = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width), height: CGFloat(image.height)))
            notice = nil
        } catch {
            await router.cancelInvite()
            notice = error.localizedDescription
        }
    }

    func cancelInvitation() async {
        await router?.cancelInvite()
        invitation = nil
        qrImage = nil
    }

    func revoke(_ credential: HostCredential) async {
        do {
            try await router?.revoke(credential.id)
            peers = await router?.paired() ?? []
        } catch { notice = error.localizedDescription }
    }

    func localCommand(_ command: CommandKind, seconds: Int? = nil) async {
        guard let engine, let status, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let response = try await engine.handle(Request(type: command, accountId: status.accountId,
                durationSeconds: seconds, expectedRevision: status.revision))
            self.status = response.status
            notice = response.message
        } catch { notice = error.localizedDescription; self.status = nil }
    }

    func checkLab() async {
        guard admin, let account = accounts.first(where: { $0.id == selection && $0.shortName == "maclocker-test" }) else {
            labAvailable = false; notice = "Select the standard maclocker-test account."; return
        }
        let id = account.id
        do {
            let response = try await Task.detached { try LabIPC.send(.init(action: .status, accountId: id, until: nil)) }.value
            labAvailable = true
            notice = response.message
        } catch { labAvailable = false; notice = error.localizedDescription }
    }

    func registerLabDaemon() {
        guard admin, accounts.contains(where: { $0.id == selection && $0.shortName == "maclocker-test" }) else { return }
        do {
            let service = SMAppService.daemon(plistName: "com.dimonsmart.maclocker.lab.plist")
            if service.status == .notRegistered { try service.register() }
            notice = "Daemon registration: \(String(describing: service.status)). Approve in Login Items if requested. No restriction is applied."
        } catch { notice = "Daemon registration failed: \(error.localizedDescription). Use the foreground CLI experiment instead." }
    }

    func setLoginItem(_ enabled: Bool) {
        do {
            let service = SMAppService.mainApp
            if enabled { try service.register() } else { try service.unregister() }
            updateServiceStatus()
        } catch {
            notice = error.localizedDescription
            updateServiceStatus()
        }
    }

    private func updateServiceStatus() { loginItemEnabled = SMAppService.mainApp.status == .enabled }

    private func identityFor(account: LocalAccount, mode: EnforcementMode) -> UUID {
        // A lab experiment has a fresh identity. A prior simulation or prior
        // lab invitation never authorizes a newly armed experimental session.
        if mode == .experimental { return UUID() }
        let key = "deviceID.\(mode.rawValue).\(account.id)"
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    private func supportDirectory() throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            .appendingPathComponent("MacLocker", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        return directory
    }

    private struct ModelError: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }
}
