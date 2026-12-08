import SwiftUI
import CoreImage.CIFilterBuiltins
import AVFoundation

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct QRDisplaySheet: View {
    let profile: Profile
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var showShare = false

    private var linkText: String {
        (try? profile.shareLink()) ?? ""
    }

    private var qrImage: UIImage? {
        guard !linkText.isEmpty, linkText.utf8.count <= 2900 else { return nil }
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(linkText.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cgImg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImg)
    }

    var body: some View {
        NavigationView {
            ZStack {
                LanunColors.bg.ignoresSafeArea()
                VStack(spacing: 18) {
                    Text(profile.name)
                        .font(.headline)
                        .foregroundColor(LanunColors.textPrimary)

                    if let uiImage = qrImage {
                        Image(uiImage: uiImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 240, height: 240)
                            .padding(16)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        Text("This node does not fit in a QR code.")
                            .foregroundColor(LanunColors.warnAmber)
                            .padding()
                    }

                    Text("This link may include node credentials.")
                        .font(.caption)
                        .foregroundColor(LanunColors.textSecondary)

                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = linkText
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy Link", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .lanunGlass(highlighted: copied, radius: 12)
                        .foregroundColor(LanunColors.cyanText)

                        if qrImage != nil {
                            Button {
                                showShare = true
                            } label: {
                                Label("Share QR", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .lanunGlass(radius: 12)
                            .foregroundColor(LanunColors.textPrimary)
                        }
                    }
                    .padding(.horizontal)

                    Spacer()
                }
                .padding(.top, 24)
            }
            .navigationTitle("Node QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .foregroundColor(LanunColors.cyanText)
                }
            }
            .sheet(isPresented: $showShare) {
                if let img = qrImage {
                    ActivityShareSheet(items: [img])
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct QRScannerSheet: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var permissionDenied = false

    var body: some View {
        NavigationView {
            ZStack {
                LanunColors.bg.ignoresSafeArea()
                if permissionDenied {
                    VStack(spacing: 14) {
                        Image(systemName: "camera.fill")
                            .font(.largeTitle)
                            .foregroundColor(LanunColors.cyanText)
                        Text("Camera permission is needed to scan QR codes.")
                            .multilineTextAlignment(.center)
                            .foregroundColor(LanunColors.textPrimary)
                        Button("Import from Clipboard") {
                            if let s = UIPasteboard.general.string {
                                onScanned(s)
                            }
                            dismiss()
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .lanunGlass(highlighted: true, radius: 12)
                        .foregroundColor(LanunColors.cyanText)
                    }
                    .padding()
                } else {
                    CameraQRView(
                        onCode: { code in
                            onScanned(code)
                            dismiss()
                        },
                        onPermissionDenied: {
                            permissionDenied = true
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(LanunColors.cyanText)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct CameraQRView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onPermissionDenied: () -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onCode = onCode
        vc.onDenied = onPermissionDenied
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        var onDenied: (() -> Void)?
        private let session = AVCaptureSession()
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var finished = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            checkAndStart()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning {
                DispatchQueue.global(qos: .userInitiated).async {
                    self.session.stopRunning()
                }
            }
        }

        private func checkAndStart() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                setupSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    DispatchQueue.main.async {
                        if granted { self.setupSession() } else { self.onDenied?() }
                    }
                }
            default:
                DispatchQueue.main.async { self.onDenied?() }
            }
        }

        private func setupSession() {
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                onDenied?()
                return
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            previewLayer = layer

            DispatchQueue.global(qos: .userInitiated).async {
                self.session.startRunning()
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !finished,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let val = obj.stringValue, !val.isEmpty else { return }
            finished = true
            session.stopRunning()
            onCode?(val)
        }
    }
}
