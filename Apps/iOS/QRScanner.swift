@preconcurrency import AVFoundation
import SwiftUI
import UIKit

struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onError: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onCode = onCode
        controller.onError = onError
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        controller.onCode = onCode
        controller.onError = onError
    }
}

/// The camera is only used during explicit pairing. No frames are retained or
/// transmitted. Session configuration/start/stop are serialized off the UI thread.
final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?
    private let camera = CameraCapture()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var visible = false
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let preview = AVCaptureVideoPreviewLayer(session: camera.session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        previewLayer = preview
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.visible else { return }
                    if granted { self.configure() }
                    else { self.onError?("Camera access was denied. Paste the pairing code instead.") }
                }
            }
        default: onError?("Camera access is unavailable. Paste the pairing code instead.")
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        camera.stop()
    }

    private func configure() {
        guard visible else { return }
        camera.start(delegate: self) { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.visible else { return }
                self.onError?(message)
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard visible, !delivered, let code = metadataObjects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
        delivered = true
        camera.stop()
        onCode?(code)
    }
}

private final class CameraCapture: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "MacLocker.QRScanner")
    private var configured = false

    func start(delegate: AVCaptureMetadataOutputObjectsDelegate, fail: @escaping (String) -> Void) {
        queue.async {
            if !self.configured {
                guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera) else {
                    fail("No camera is available. Paste the pairing code instead.")
                    return
                }
                let output = AVCaptureMetadataOutput()
                self.session.beginConfiguration()
                guard self.session.canAddInput(input), self.session.canAddOutput(output) else {
                    self.session.commitConfiguration()
                    fail("Could not start the camera. Paste the pairing code instead.")
                    return
                }
                self.session.addInput(input)
                self.session.addOutput(output)
                output.setMetadataObjectsDelegate(delegate, queue: .main)
                guard output.availableMetadataObjectTypes.contains(.qr) else {
                    self.session.removeOutput(output)
                    self.session.removeInput(input)
                    self.session.commitConfiguration()
                    fail("This camera cannot read QR codes. Paste the pairing code instead.")
                    return
                }
                output.metadataObjectTypes = [.qr]
                self.session.commitConfiguration()
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }
}
