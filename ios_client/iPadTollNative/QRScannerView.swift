import SwiftUI
import AVFoundation
import UIKit

/// Full-screen QR scanner sheet for iPad Toll v2.0 pairing payloads:
/// `{"v":2,"ip":"...","port":8080,"pin":"123456","fp":"<sha256-hex>","tls":true}`
struct QRScannerSheet: View {
    let onPaired: (QRPairingPayload) -> Void
    let onCancel: () -> Void

    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            ZStack {
                QRCameraRepresentable(
                    onCodeScanned: { raw in
                        handleScannedString(raw)
                    },
                    onError: { err in
                        errorMessage = err
                    }
                )
                .ignoresSafeArea()

                // Framing reticle
                VStack(spacing: 16) {
                    Spacer()
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.cyan, lineWidth: 3)
                        .frame(width: 260, height: 260)
                        .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))

                    Text("Irányítsd a kamerát a Windows tálcaikon QR-kódjára")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())

                    if let err = errorMessage {
                        Text(err)
                            .font(.caption.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.red.opacity(0.85), in: Capsule())
                    }
                    Spacer()
                }
                .padding()
            }
            .navigationTitle("QR-kód párosítás")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Mégse") { onCancel() }
                }
            }
        }
    }

    private func handleScannedString(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let payload = try? JSONDecoder().decode(QRPairingPayload.self, from: data),
              !payload.ip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...65535).contains(payload.port) else {
            errorMessage = "Érvénytelen iPad Toll QR-kód"
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onPaired(payload)
    }
}

private struct QRCameraRepresentable: UIViewControllerRepresentable {
    let onCodeScanned: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onCodeScanned = onCodeScanned
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {
        uiViewController.onCodeScanned = onCodeScanned
        uiViewController.onError = onError
    }
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeScanned: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.ipadtoll.qr.camera")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var hasScannedValidCode = false
    private var isConfigured = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        checkPermissionAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updateVideoOrientation()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func checkPermissionAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.configureAndStart()
                    } else {
                        self?.onError?("Kamera hozzáférés megtagadva a Beállításokban.")
                    }
                }
            }
        default:
            DispatchQueue.main.async { [weak self] in
                self?.onError?("Engedélyezd a kamerát a Beállítások -> iPad Toll menüben.")
            }
        }
    }

    private func configureAndStart() {
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.insertSublayer(preview, at: 0)
        previewLayer = preview
        updateVideoOrientation()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                self.session.beginConfiguration()
                defer { self.session.commitConfiguration() }

                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    DispatchQueue.main.async {
                        self.onError?("Nem található használható kamera ezen az eszközön.")
                    }
                    return
                }
                self.session.addInput(input)

                let metadataOutput = AVCaptureMetadataOutput()
                guard self.session.canAddOutput(metadataOutput) else {
                    DispatchQueue.main.async {
                        self.onError?("A QR-olvasó kimenet nem inicializálható.")
                    }
                    return
                }
                self.session.addOutput(metadataOutput)
                metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                metadataOutput.metadataObjectTypes = [.qr]
                self.isConfigured = true
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    private func updateVideoOrientation() {
        guard let connection = previewLayer?.connection,
              connection.isVideoOrientationSupported,
              let orientation = view.window?.windowScene?.interfaceOrientation else {
            return
        }
        switch orientation {
        case .landscapeLeft:
            connection.videoOrientation = .landscapeLeft
        case .landscapeRight:
            connection.videoOrientation = .landscapeRight
        case .portraitUpsideDown:
            connection.videoOrientation = .portraitUpsideDown
        default:
            connection.videoOrientation = .portrait
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !hasScannedValidCode,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue else {
            return
        }
        hasScannedValidCode = true
        onCodeScanned?(value)
        // Re-arm after 1.5s if the payload turned out to be invalid
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.hasScannedValidCode = false
        }
    }
}
