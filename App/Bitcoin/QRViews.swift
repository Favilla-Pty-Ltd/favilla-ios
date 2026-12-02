// QRViews.swift - QR codes out and in for BITCOIN mode: a still code (an
// address), an animated one (a PSBT or a wallet for the KEY's camera), and the
// iPhone's camera reading the KEY's screen, single codes or animated URs.
import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI

enum QR {
    /// A QR code as crisp black-on-white pixels. Upper-case text of the QR alphanumeric set makes a smaller code.
    static func image(_ text: String, correction: String = "L") -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = correction
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// One QR code on a white card (white whatever the appearance: cameras need the contrast).
struct QRCard: View {
    let text: String
    var body: some View {
        Group {
            if let img = QR.image(text) {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
            } else {
                Text("This is too long for one QR code.").font(Brand.small).foregroundStyle(.black).padding(24)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel("QR code")
    }
}

/// An animated UR for the KEY's camera: the parts in turn, then mixed parts for as long as it shows.
struct AnimatedQR: View {
    let make: () -> UREncoder
    var interval: TimeInterval = 0.25
    @State private var encoder: UREncoder?
    @State private var part = ""
    @State private var shown = 0
    private let tick = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 10) {
            // UR text is case-blind; upper case packs into a smaller, easier code.
            QRCard(text: part.uppercased())
            if let e = encoder, !e.isSinglePart {
                Text("Frame \(((shown - 1) % max(1, e.seqLen)) + 1) of \(e.seqLen), repeating").font(Brand.small).foregroundStyle(Brand.grey)
            }
        }
        .onAppear { if encoder == nil { var e = make(); part = e.nextPart(); shown = 1; encoder = e } }
        .onReceive(tick) { _ in
            guard var e = encoder, !e.isSinglePart, Demo.mode == nil else { return }
            part = e.nextPart(); shown += 1; encoder = e
        }
    }
}

/// What a scan gave: plain text from one code, or a finished UR.
enum Scanned { case text(String), ur(type: String, cbor: Data) }

/// The camera, reading QR codes until one whole thing is in: a single code, or every part of an animated UR.
struct QRScanner: View {
    var hint: String
    var onResult: (Scanned) -> Void
    var onCancel: () -> Void
    @State private var decoder = URDecoder()
    @State private var denied = false
    @State private var done = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Lockup(mark: 22, word: 15)
                Spacer()
                Button("Close", action: onCancel).font(Brand.body).foregroundStyle(Brand.grey)
            }
            Text(hint).font(Brand.font(18, .semibold)).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            ZStack {
                if denied || Demo.mode != nil {
                    RoundedRectangle(cornerRadius: 14).fill(Brand.card)
                    Text(denied ? "Favilla isn't allowed to use the camera. iPhone Settings > Favilla > Camera." : "The camera shows here.")
                        .font(Brand.body).foregroundStyle(Brand.grey).multilineTextAlignment(.center).padding(24)
                } else {
                    CameraView(onCode: got, onDenied: { denied = true }).clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            if decoder.expected > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: decoder.progress).tint(Brand.brass)
                    Text("Reading an animated code: \(Int(decoder.progress * 100))%. Hold steady.").font(Brand.small).foregroundStyle(Brand.grey)
                }
            } else {
                Text("Hold the iPhone about a hand's width from the KEY's screen.").font(Brand.small).foregroundStyle(Brand.grey)
            }
            Spacer()
        }
        .padding(20)
        .background(Brand.bg.ignoresSafeArea())
    }

    private func got(_ s: String) {
        guard !done else { return }
        if s.lowercased().hasPrefix("ur:") {
            var d = decoder
            guard d.receive(s) else { return }
            decoder = d
            if let cbor = d.result, let type = d.type { done = true; onResult(.ur(type: type, cbor: cbor)) }
        } else if decoder.expected == 0 {
            done = true; onResult(.text(s))
        }
    }
}

private struct CameraView: UIViewRepresentable {
    var onCode: (String) -> Void
    var onDenied: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode) }

    func makeUIView(context: Context) -> Preview {
        let v = Preview()
        v.backgroundColor = .black
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                guard ok else { onDenied(); return }
                context.coordinator.start(v)
            }
        }
        return v
    }
    func updateUIView(_ v: Preview, context: Context) {}
    static func dismantleUIView(_ v: Preview, coordinator: Coordinator) { coordinator.stop() }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var video: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onCode: (String) -> Void
        let session = AVCaptureSession()
        private let q = DispatchQueue(label: "io.favillakey.qrscan")
        init(_ f: @escaping (String) -> Void) { onCode = f }

        func start(_ v: Preview) {
            guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back), let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else { return }
            session.addInput(input)
            let out = AVCaptureMetadataOutput()
            guard session.canAddOutput(out) else { return }
            session.addOutput(out)
            out.setMetadataObjectsDelegate(self, queue: .main)
            if out.availableMetadataObjectTypes.contains(.qr) { out.metadataObjectTypes = [.qr] }
            // A small screen held close: focus near, and keep refocusing.
            if (try? cam.lockForConfiguration()) != nil {
                if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
                if cam.isAutoFocusRangeRestrictionSupported { cam.autoFocusRangeRestriction = .near }
                cam.unlockForConfiguration()
            }
            v.video.session = session
            v.video.videoGravity = .resizeAspectFill
            q.async { self.session.startRunning() }
        }
        func stop() { q.async { if self.session.isRunning { self.session.stopRunning() } } }

        func metadataOutput(_ o: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from c: AVCaptureConnection) {
            for case let m as AVMetadataMachineReadableCodeObject in objects { if let s = m.stringValue { onCode(s) } }
        }
    }
}
