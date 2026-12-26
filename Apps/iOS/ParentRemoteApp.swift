import SwiftUI
import UIKit
import MacLockerCore

@main
@MainActor
struct ParentRemoteApp: App {
    var body: some Scene {
        WindowGroup { ParentRemoteView() }
    }
}

@MainActor
struct ParentRemoteView: View {
    @StateObject private var model = RemoteViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairingSheet = false
    @State private var forgetAlert = false
    @State private var unlockAlert = false
    @State private var chosenMinutes = 15
    @State private var customDuration = false
    @State private var customMinutes = 20

    private let columns = [GridItem(.adaptive(minimum: 84), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.isPaired || model.isDemo {
                        deviceHeader
                        statusCard
                        if let failure = model.failure { messageCard(failure, icon: "exclamationmark.triangle.fill", color: .orange) }
                        if let notice = model.notice { messageCard(notice, icon: "info.circle.fill", color: .blue) }
                        if model.hasPending {
                            messageCard("The previous command is awaiting confirmation. Refresh before sending another one.", icon: "clock.badge.questionmark", color: .orange)
                        }
                        if model.status != nil { controls }
                        if model.isDemo { demoNote }
                    } else {
                        noDevice
                        if let failure = model.failure { messageCard(failure, icon: "exclamationmark.triangle.fill", color: .orange) }
                    }
                }
                .padding(20)
                .frame(maxWidth: 570)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("MacLocker")
            .toolbar { ToolbarItem(placement: .primaryAction) { settingsMenu } }
            .refreshable { await model.refresh() }
            .sheet(isPresented: $pairingSheet) {
                PairingView { code in Task { await model.pair(code) } }
            }
            .alert("Forget this Mac?", isPresented: $forgetAlert) {
                Button("Forget", role: .destructive) { model.forget() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the pairing secret from this iPhone. To revoke access, also remove the phone in the Mac companion settings. It does not remove an existing restriction.")
            }
            .alert("Unlock now?", isPresented: $unlockAlert) {
                Button("Unlock") { Task { await model.unlock() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The current restriction will end immediately if the Mac confirms the command.") }
            .onChange(of: model.maxDurationMinutes) { maximum in
                chosenMinutes = min(chosenMinutes, maximum)
                customMinutes = min(customMinutes, maximum)
            }
            .task(id: refreshKey) {
                guard scenePhase == .active, model.isPaired || model.isDemo else { return }
                while !Task.isCancelled {
                    await model.refresh()
                    do { try await Task.sleep(nanoseconds: 20_000_000_000) }
                    catch { return }
                }
            }
        }
    }

    private var refreshKey: String {
        "\(scenePhase)-\(model.pairing?.clientId.uuidString ?? "none")-\(model.isDemo)"
    }

    private var settingsMenu: some View {
        Menu {
            if model.isDemo {
                Button { model.exitDemo() } label: { Label("Leave demo", systemImage: "arrow.uturn.backward") }
            } else {
                Button { pairingSheet = true } label: { Label(model.isPaired ? "Pair another Mac" : "Pair Mac", systemImage: "qrcode.viewfinder") }
                    .disabled(model.busy || model.hasPending)
                if model.isPaired {
                    Button { Task { await model.refresh() } } label: { Label("Refresh status", systemImage: "arrow.clockwise") }
                        .disabled(model.busy)
                    Button(role: .destructive) { forgetAlert = true } label: { Label("Forget this Mac", systemImage: "trash") }
                        .disabled(model.busy)
                }
                Button { model.enterDemo() } label: { Label("Try demo", systemImage: "play.rectangle") }
                    .disabled(model.busy || model.hasPending)
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3)
                .accessibilityLabel("MacLocker settings")
        }
    }

    private var noDevice: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "desktopcomputer.and.arrow.down")
                .font(.system(size: 60, weight: .light)).foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Less screen time, one tap away.").font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
            Text("Pair your iPhone with the Mac companion to pause the child's account for a short break, homework or family time.")
                .foregroundStyle(.secondary)
            Button { pairingSheet = true } label: {
                Label("Pair a Mac", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.borderedProminent)
            Button { model.enterDemo() } label: {
                Text("Explore demo").frame(maxWidth: .infinity, minHeight: 38)
            }.buttonStyle(.bordered)
            Label("Local connection only · Wi-Fi or Bluetooth", systemImage: "lock.shield")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }

    private var deviceHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "desktopcomputer")
                    .font(.title2).foregroundStyle(.tint)
                    .frame(width: 50, height: 50)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.deviceName).font(.headline)
                    Text(model.accountName).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if model.busy { ProgressView().accessibilityLabel("Connecting") }
                else {
                    Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise").font(.title3) }
                        .accessibilityLabel("Refresh Mac status")
                }
            }
            HStack(spacing: 8) {
                Image(systemName: linkIcon)
                    .accessibilityHidden(true)
                Text(linkText).font(.subheadline.weight(.semibold))
                Spacer()
                if let last = model.lastVerifiedAt {
                    Text(last, style: .relative).font(.caption).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(model.link == .offline ? Color.secondary : Color.accentColor)
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var linkIcon: String {
        switch model.link {
        case .wifi: return "wifi"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .offline: return "wifi.slash"
        case .demo: return "play.circle"
        }
    }

    private var linkText: String {
        switch model.link {
        case .wifi: return "Connected via Wi-Fi"
        case .bluetooth: return "Connected via Bluetooth"
        case .offline: return model.busy ? "Finding Mac…" : "Offline · last known status"
        case .demo: return "Demo only"
        }
    }

    private var statusCard: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let deadline = model.status?.lockedUntil
            let locked = deadline.map { $0 > context.date } ?? false
            let expired = deadline.map { $0 <= context.date } ?? false
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Account status", systemImage: locked ? "lock.fill" : "person.crop.circle")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if model.status?.enforcement == .simulation {
                        Text("SIMULATION").font(.caption2.weight(.bold)).padding(6).background(.yellow.opacity(0.25), in: Capsule())
                    } else if model.status?.enforcement == .experimental {
                        Text("LAB ONLY").font(.caption2.weight(.bold)).padding(6).background(.orange.opacity(0.25), in: Capsule())
                    }
                }
                if let deadline, locked {
                    Text(countdown(deadline.timeIntervalSince(context.date)))
                        .font(.system(size: 54, weight: .semibold, design: .rounded)).monospacedDigit()
                        .accessibilityLabel("Estimated remaining time \(countdown(deadline.timeIntervalSince(context.date)))")
                    Text("Estimated time remaining · Mac controls expiry")
                        .font(.subheadline)
                    Text("Until \(deadline.formatted(date: .omitted, time: .shortened)) (phone time zone)")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if expired {
                    Text("Deadline has passed").font(.title2.bold())
                    Text("Refresh to confirm whether the Mac removed the restriction.").font(.subheadline)
                } else if model.status != nil {
                    Text("Available").font(.largeTitle.bold())
                    Text("No active restriction in the last confirmed Mac status.").font(.subheadline)
                } else {
                    Text("Not confirmed").font(.title2.bold())
                    Text("Connect to the Mac to check the child's account.").font(.subheadline)
                }
                if let detail = model.status?.detail, !detail.isEmpty {
                    Text(detail).font(.footnote.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            .background(locked ? Color.accentColor.opacity(0.14) : Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var controls: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let deadline = model.status?.lockedUntil
            let locked = deadline.map { $0 > context.date } ?? false
            let expired = deadline.map { $0 <= context.date } ?? false
            let maximum = model.maxDurationMinutes
            let presets = maximum <= 2 ? Array(1...maximum) : [5, 10, 15, 30, 45, 60].filter { $0 <= maximum }
            let selected = min(maximum, customDuration ? customMinutes : chosenMinutes)
            VStack(alignment: .leading, spacing: 14) {
                Text(locked ? "Extend restriction" : "Restrict account for").font(.headline)
                if model.status?.enforcement == .experimental {
                    Text("Hardware validation only. The Mac limits each lab restriction to two minutes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(presets, id: \.self) { minutes in
                        Button {
                            chosenMinutes = minutes
                            customDuration = false
                        } label: {
                            Text("\(minutes) min").font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(!customDuration && selected == minutes ? Color.accentColor.opacity(0.15) : Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(!customDuration && selected == minutes ? Color.accentColor : Color.clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(!customDuration && selected == minutes ? .isSelected : [])
                    }
                }
                Toggle("Custom duration", isOn: $customDuration).font(.subheadline)
                if customDuration {
                    Stepper(value: $customMinutes, in: 1...maximum) {
                        Text("\(customMinutes) min").monospacedDigit()
                    }
                }
                Button {
                    Task {
                        if locked { await model.extend(minutes: selected) }
                        else { await model.lock(minutes: selected) }
                    }
                } label: {
                    Label(locked ? "Extend by \(selected) min" : "Lock for \(selected) min", systemImage: locked ? "clock.badge.plus" : "lock.fill")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canModify || expired)
                if locked || expired {
                    Button { unlockAlert = true } label: {
                        Label("Unlock now", systemImage: "lock.open.fill").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.canModify)
                }
                if !model.canModify || expired {
                    Text("Refresh the Mac status before sending another command.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var demoNote: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Demo mode does not contact a Mac or change any account.").font(.footnote).foregroundStyle(.secondary)
            Button("Leave demo") { model.exitDemo() }.buttonStyle(.bordered)
        }
    }

    private func messageCard(_ message: String, icon: String, color: Color) -> some View {
        Label {
            Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: icon).foregroundStyle(color) }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
    }

    private func countdown(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(ceil(interval)))
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60) : String(format: "%02d:%02d", minutes, seconds % 60)
    }
}
