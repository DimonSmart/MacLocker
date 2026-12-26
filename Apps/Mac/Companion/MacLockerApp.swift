import SwiftUI
import AppKit
import MacLockerCore

@main
@MainActor
struct MacLockerApp: App {
    @StateObject private var model = MacModel()
    @NSApplicationDelegateAdaptor(CompanionDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("MacLocker") {
            CompanionView(model: model)
                .frame(minWidth: 650, idealWidth: 740, minHeight: 610, idealHeight: 740)
                .task { await model.start() }
        }
        .defaultSize(width: 740, height: 740)
    }
}

/// Closing the settings window is not meant to stop the two host transports.
/// Quitting the application does; the experimental daemon has its own deadline.
final class CompanionDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private struct CompanionView: View {
    @ObservedObject var model: MacModel
    @State private var customMinutes = 15
    @State private var revokeCandidate: HostCredential?
    @State private var showLabRegistration = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                statusCard
                setupCard
                connections
                pairingCard
                if let notice = model.notice {
                    Label(notice, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if model.busy { ProgressView().controlSize(.small) }
                Text("Quit MacLocker to stop Wi-Fi and Bluetooth. In the hardware lab, an already-applied authentication policy expires independently; use the recovery CLI if needed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .confirmationDialog("Revoke this phone?", isPresented: Binding(
            get: { revokeCandidate != nil }, set: { if !$0 { revokeCandidate = nil } }),
            titleVisibility: .visible) {
                Button("Revoke access", role: .destructive) {
                    if let credential = revokeCandidate { Task { await model.revoke(credential) } }
                }
                Button("Cancel", role: .cancel) { revokeCandidate = nil }
            } message: { Text("The phone must scan a new pairing QR. An active restriction is not changed.") }
        .confirmationDialog("Register the experimental service?", isPresented: $showLabRegistration, titleVisibility: .visible) {
            Button("Register lab daemon") { model.registerLabDaemon() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("First run the explicit administrator configuration for the disposable maclocker-test account. This only requests launchd registration; it does not apply a policy.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text("MacLocker").font(.largeTitle.bold())
                Text("Local parental control · macOS companion").foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Open at login", isOn: Binding(get: { model.loginItemEnabled },
                                                   set: { model.setLoginItem($0) }))
                .toggleStyle(.switch).controlSize(.small)
        }
    }

    private var statusCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: model.status == nil ? "exclamationmark.shield" :
                            (model.isRestricted ? "lock.fill" : "lock.open"))
                        .font(.system(size: 24))
                        .foregroundStyle(model.isRestricted ? Color.orange : Color.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.activeAccount?.name ?? "No active account").font(.title2.bold())
                        Text(model.status == nil ? "Status unavailable" :
                             (model.isRestricted ? "Restriction timer active" : "No active restriction"))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.isRestricted {
                        Text(String(format: "%02d:%02d", model.remainingSeconds / 60, model.remainingSeconds % 60))
                            .font(.system(size: 32, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                    }
                }
                if model.activeMode == .simulation {
                    Label("Simulation — the real Mac account is not being locked.", systemImage: "testtube.2").foregroundStyle(.secondary)
                } else {
                    Label("Authentication-policy lab only. Already-active graphical sessions must be locked manually for the test.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Divider()
                if model.isRestricted {
                    HStack {
                        Button(model.activeMode == .experimental ? "Extend 30 sec" : "Extend 5 min") {
                            Task { await model.localCommand(.extend, seconds: model.activeMode == .experimental ? 30 : 300) }
                        }
                        Button("Unlock") { Task { await model.localCommand(.unlock) } }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    HStack {
                        ForEach(model.activeMode == .experimental ? [1, 2] : [5, 10, 15, 30, 45, 60], id: \.self) { minutes in
                            Button("\(minutes) min") { Task { await model.localCommand(.lock, seconds: minutes * 60) } }
                        }
                    }
                    HStack {
                        Stepper("Custom: \(min(customMinutes, model.maxMinutes)) min", value: $customMinutes, in: 1...model.maxMinutes)
                            .fixedSize()
                        Button("Start timer") {
                            Task { await model.localCommand(.lock, seconds: min(customMinutes, model.maxMinutes) * 60) }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .disabled(model.busy || model.status == nil)
            .padding(8)
        } label: { Text("Current restriction").font(.headline) }
        .onChange(of: model.activeMode) { _ in customMinutes = min(customMinutes, model.maxMinutes) }
    }

    private var setupCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Picker("Account", selection: $model.selection) {
                        ForEach(model.accounts) { account in
                            Text(account.shortName == "simulation" ? "Demo child" : "\(account.name) (\(account.shortName))").tag(account.id)
                        }
                    }.frame(maxWidth: 355)
                    Picker("Mode", selection: $model.selectedMode) {
                        Text("Simulation").tag(EnforcementMode.simulation)
                        Text("Disposable-account lab").tag(EnforcementMode.experimental)
                    }
                    Button("Apply") { Task { await model.applySelection() } }.buttonStyle(.borderedProminent)
                }
                if model.selectedMode == .experimental {
                    Text("Advanced hardware verification only. Administrator setup required; use a disposable standard account named maclocker-test. Maximum 2 minutes. No immediate GUI lock is promised.")
                        .font(.callout).foregroundStyle(.orange)
                    HStack {
                        Button("Register lab daemon…") { showLabRegistration = true }
                        Button("Check helper") { Task { await model.checkLab() } }
                        if model.labAvailable { Label("Helper reachable", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    }.disabled(!model.admin)
                }
                Text("Changing accounts or operating modes changes the pairing identity. An active restriction must finish or be unlocked first.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(8)
        } label: { Text("Account setup").font(.headline) }
        .disabled(model.busy)
    }

    private var connections: some View {
        GroupBox {
            HStack(spacing: 24) {
                Label("Wi-Fi: \(model.wifiState)", systemImage: "wifi")
                Divider().frame(height: 22)
                Label("Bluetooth: \(model.bleState)", systemImage: "antenna.radiowaves.left.and.right")
                Spacer(minLength: 0)
            }.padding(8)
        } label: { Text("Local transports").font(.headline) }
    }

    private var pairingCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Connect a parent's iPhone").font(.headline)
                        Text("A pairing invitation can be claimed once within five minutes. Show it only to the parent's phone.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if model.invitation != nil {
                        Button("Cancel QR") { Task { await model.cancelInvitation() } }
                    } else {
                        Button("Generate pairing QR") { Task { await model.makeInvitation() } }
                            .buttonStyle(.borderedProminent).disabled(!model.canPair)
                    }
                }
                if let image = model.qrImage {
                    HStack {
                        Spacer()
                        VStack(spacing: 5) {
                            Image(nsImage: image).interpolation(.none).resizable()
                                .scaledToFit().frame(width: 245, height: 245)
                                .padding(10).background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            Text("Scan from Parent Remote").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                Divider()
                Text("Authorized phones").font(.headline)
                if model.peers.isEmpty {
                    Text("No phones connected to this account and mode.").foregroundStyle(.secondary)
                } else {
                    ForEach(model.peers) { peer in
                        HStack {
                            Image(systemName: "iphone")
                            VStack(alignment: .leading) {
                                Text("Phone \(peer.id.uuidString.prefix(8))")
                                Text(peer.pairedAt, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Revoke", role: .destructive) { revokeCandidate = peer }
                        }
                    }
                }
            }.padding(8)
        } label: { Text("Pairing & access").font(.headline) }
    }
}
