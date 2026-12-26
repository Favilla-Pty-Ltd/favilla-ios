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
    var inset: CGFloat = 14
    var body: some View {
        Group {
            if let img = QR.image(text) {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
            } else {
                Text("This is too long for one QR code.").font(Brand.small).foregroundStyle(.black).padding(24)
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel("QR code")
    }
}

/// An animated UR for the KEY's camera: the parts in turn, then mixed parts for as long as it shows.
/// The owner sets the pace and the size of the squares (3 Dec 2026): a slower run and bigger squares are
/// easier for a small camera, at the cost of more frames. Tap the code to fill the screen with it.
struct AnimatedQR: View {
    /// Makes the encoder for a frame size in bytes.
    let make: (Int) -> UREncoder
    /// The reader's limit on frames (the KEY takes 32); the frame size is raised to stay inside it.
    var maxFrames = 32
    /// Only the plain parts, in turn, over and over (no mixed parts): what the KEY's vault reader was tested with.
    var plainOnly = false
    /// The simpler pages (26 Dec 2026): the code alone. The speed and size sliders are on the full-screen
    /// page, a tap on the code away.
    var bare = false
    @AppStorage("btcQRSeconds") private var seconds = 0.3        // per frame
    @AppStorage("btcQRBytes") private var bytes = 150.0          // per frame: fewer makes bigger squares
    @State private var encoder: UREncoder?
    @State private var part = ""
    @State private var shown = 0
    @State private var full = false
    @State private var made = 150          // the frame size the encoder in use was made with

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { full = true } label: { QRCard(text: part.uppercased(), inset: 10) }.buttonStyle(.plain)
                .accessibilityHint("Shows the code on the whole screen")
            if !bare {
                status
                controls
            }
        }
        .onAppear { if encoder == nil { rebuild() } }
        .task(id: seconds) { await run() }
        .fullScreenCover(isPresented: $full) { fullScreen }
    }

    private var status: some View {
        HStack {
            if let e = encoder, !e.isSinglePart {
                Text("Frame \(((shown - 1) % max(1, e.seqLen)) + 1) of \(e.seqLen), repeating").font(Brand.small).foregroundStyle(Brand.grey)
            } else { Text("One code").font(Brand.small).foregroundStyle(Brand.grey) }
            Spacer()
            Button("Full screen") { full = true }.font(Brand.font(14, .semibold)).foregroundStyle(Brand.brass)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Speed").font(Brand.small).foregroundStyle(Brand.grey).frame(width: 58, alignment: .leading)
                Text("Slow").font(Brand.font(11)).foregroundStyle(Brand.faint)
                // Left is slow: the slider holds frames a second, the setting seconds a frame.
                Slider(value: Binding(get: { 1 / seconds }, set: { seconds = 1 / $0 }), in: 0.5...8).tint(Brand.brassFill)
                Text("Fast").font(Brand.font(11)).foregroundStyle(Brand.faint)
            }
            HStack(spacing: 10) {
                Text("Squares").font(Brand.small).foregroundStyle(Brand.grey).frame(width: 58, alignment: .leading)
                Text("Big").font(Brand.font(11)).foregroundStyle(Brand.faint)
                Slider(value: Binding(get: { bytes }, set: { bytes = ($0 / 10).rounded() * 10; rebuild() }), in: 40...250).tint(Brand.brassFill)
                Text("Small").font(Brand.font(11)).foregroundStyle(Brand.faint)
            }
            Text(String(format: "%.1f frames a second", 1 / seconds) + " · \(Int(bytes)) bytes a frame").font(Brand.font(11)).foregroundStyle(Brand.faint)
        }
    }

    /// The code alone, as large as the screen allows, on white, with the screen at full brightness while it shows.
    private var fullScreen: some View {
        FullScreenQR(text: part.uppercased(), caption: encoder.map { $0.isSinglePart ? "" : "Frame \(((shown - 1) % max(1, $0.seqLen)) + 1) of \($0.seqLen)" } ?? "", controls: AnyView(controls)) { full = false }
    }

    /// A new encoder at the chosen frame size, raised if that many frames would be more than the reader takes.
    private func rebuild() {
        var size = Int(bytes)
        var e = make(size)
        while e.seqLen > maxFrames && size < 400 { size += 10; e = make(size) }
        part = e.nextPart(); shown = 1; encoder = e; made = size
    }

    private func run() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000))
            guard var e = encoder, !e.isSinglePart, Demo.mode == nil else { continue }
            if plainOnly && Int(e.seqNum) >= e.seqLen { e = make(made) }
            part = e.nextPart(); shown += 1; encoder = e
        }
    }
}

private struct FullScreenQR: View {
    let text: String
    let caption: String
    let controls: AnyView
    var onClose: () -> Void
    @State private var brightness: CGFloat = 0.5

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(caption).font(Brand.small).foregroundStyle(Brand.grey)
                Spacer()
                Button("Close", action: onClose).font(Brand.body).foregroundStyle(Brand.brass)
            }
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
            QRCard(text: text, inset: 6).padding(.horizontal, 4)
            Spacer(minLength: 0)
            controls.padding(.horizontal, 16)
        }
        .padding(.vertical, 12)
        .background(Brand.bg.ignoresSafeArea())
        .onAppear { brightness = UIScreen.main.brightness; UIScreen.main.brightness = 1; UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIScreen.main.brightness = brightness; UIApplication.shared.isIdleTimerDisabled = false }
    }
}

/// What a scan gave: plain text from one code, or a finished UR.
enum Scanned { case text(String), ur(type: String, cbor: Data) }

/// The camera, reading QR codes until one whole thing is in: a single code, or every part of an animated UR.
struct QRScanner: View {
    /// The simpler page (26 Dec 2026, firmware issue #164): a title, the "On your KEY" strip where the
    /// code is on the KEY, the camera with its corner marks, and one short line. The longer words are
    /// behind the (i). A scanner made without a title keeps the older page (`hint` as its heading).
    var title: String? = nil
    var hint: String = ""
    var more: String? = nil      // the older page: the longer words about what is being scanned, under the hint
    var from = "the KEY's screen"       // where the code is shown
    var route: KeyMenu.Route? = nil
    var prompt: KeyMenu.Prompt? = nil     // a strip that is not a KEY menu path (the browser link, firmware issue #165)
    var batch = "0 to 99"
    var info: BtcInfo? = nil
    var bar: (at: Int, count: Int)? = nil
    var onResult: (Scanned) -> Void
    var onCancel: () -> Void
    @State private var decoder = URDecoder()
    @State private var denied = false
    @State private var done = false
    @State private var showing: BtcInfo?

    var body: some View {
        if let title { simple(title) } else { older }
    }

    private func simple(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            TopBar(onBack: onCancel, info: info == nil ? nil : { showing = info })
            if let bar { StepBar(count: bar.count, at: bar.at) }
            Text(title).font(Simple.title).foregroundStyle(Brand.ink).fixedSize(horizontal: false, vertical: true)
            if let route { OnYourKey(route: route, batch: batch) }
            if let prompt { OnYourKey(prompt: prompt) }
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Brand.card)
                if denied || Demo.mode != nil {
                    Text(denied ? "Favilla isn't allowed to use the camera. iPhone Settings > Favilla > Camera." : "The camera shows here")
                        .font(Brand.font(15)).foregroundStyle(Brand.grey).multilineTextAlignment(.center).padding(40)
                } else {
                    CameraView(onCode: got, onDenied: { denied = true }).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                CornerMarks().stroke(Brand.brassFill, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Group {
                if decoder.expected > 1 {
                    VStack(spacing: 6) {
                        ProgressView(value: decoder.progress).tint(Brand.brass)
                        Text("Reading: \(Int(decoder.progress * 100))%. Hold steady.").font(Brand.font(15)).foregroundStyle(Brand.grey)
                    }
                } else {
                    Text(hint.isEmpty ? "Point this iPhone at the KEY." : hint).font(Brand.font(15)).foregroundStyle(Brand.grey)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 20)
        .background(Brand.bg.ignoresSafeArea())
        .sheet(item: $showing) { InfoSheet(info: $0) }
        .task { if Demo.mode == "btc-info" { try? await Task.sleep(nanoseconds: 1_500_000_000); showing = .priv } }
    }

    private var older: some View {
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
                Text("Hold the iPhone about a hand's width from \(from).").font(Brand.small).foregroundStyle(Brand.grey)
            }
            if let more { Text(more).font(Brand.small).foregroundStyle(Brand.grey).fixedSize(horizontal: false, vertical: true) }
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
