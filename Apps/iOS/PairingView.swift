import SwiftUI

struct PairingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var scannerOpen = false
    @State private var scanError: String?
    let pair: (String) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 60, weight: .light))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Connect your child's Mac").font(.title2.bold())
                    Text("Open MacLocker in the Mac administrator account, select the child's account and generate a pairing QR code. This code grants access to that account, so scan it privately.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { scannerOpen = true } label: {
                        Label("Scan pairing QR", systemImage: "camera.viewfinder")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    if let scanError {
                        Text(scanError).font(.footnote).foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("Or paste a pairing code").font(.headline)
                    SecureField("Pairing code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("pairingCode")
                    Button { submit(code) } label: {
                        Text("Connect").frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.bordered)
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("Your Mac administrator password is never sent to this iPhone.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .navigationTitle("Pair Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fullScreenCover(isPresented: $scannerOpen) { scanner }
        }
    }

    private var scanner: some View {
        ZStack(alignment: .top) {
            QRScanner(onCode: { value in
                // Let the parent sheet display a reviewable connect action; do
                // not keep the camera alive during network communication.
                code = value
                scannerOpen = false
            }, onError: { message in
                scanError = message
                scannerOpen = false
            })
            .ignoresSafeArea()
            VStack(spacing: 16) {
                HStack {
                    Spacer()
                    Button { scannerOpen = false } label: {
                        Image(systemName: "xmark.circle.fill").font(.title)
                    }
                    .accessibilityLabel("Close scanner")
                }
                Spacer()
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(.white.opacity(0.9), lineWidth: 3)
                    .frame(width: 240, height: 240)
                Text("Fit the MacLocker QR code inside the frame")
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(.black.opacity(0.7), in: Capsule())
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(24)
        }
    }

    private func submit(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        code = ""
        dismiss()
        pair(normalized)
    }
}
