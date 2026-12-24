import AppKit
import AVFoundation
import PDFKit
import SwiftUI
import Vision

/// Finds the square of a recovery sheet in a picture. Nothing leaves the Mac.
enum SquareReader {
    static func read(_ url: URL) -> String? {
        let isOurs = url.startAccessingSecurityScopedResource()
        defer { if isOurs { url.stopAccessingSecurityScopedResource() } }
        if let page = PDFDocument(url: url)?.page(at: 0) {
            let size = page.bounds(for: .mediaBox).size
            return read(page.thumbnail(of: NSSize(width: size.width * 2, height: size.height * 2), for: .mediaBox))
        }
        return NSImage(contentsOf: url).flatMap(read)
    }

    static func read(_ image: NSImage) -> String? { image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { read(VNImageRequestHandler(cgImage: $0)) } }

    static func read(_ picture: VNImageRequestHandler) -> String? {
        let wish = VNDetectBarcodesRequest()
        wish.symbologies = [.qr]
        try? picture.perform([wish])
        let found = (wish.results ?? []).compactMap(\.payloadStringValue)
        return found.first { $0.lowercased().hasPrefix("nwlib1") } ?? found.first
    }
}

/// What the camera sees, only while this view is shown.
struct CameraView: NSViewRepresentable {
    var onFound: @MainActor (String) -> Void

    final class Screen: NSView {
        let session = AVCaptureSession()
        private let eye = Eye(), work = DispatchQueue(label: "nostrwriter.camera")
        private let note = NSTextField(wrappingLabelWithString: "")
        private var isWanted = true

        init(_ onFound: @escaping @MainActor (String) -> Void) {
            super.init(frame: .zero)
            wantsLayer = true; layer?.backgroundColor = .black
            note.textColor = .white; note.alignment = .center
            addSubview(note)
            eye.onFound = { words in Task { @MainActor in onFound(words) } }
            Task { [weak self] in
                guard await AVCaptureDevice.requestAccess(for: .video) else { self?.say("Nostr Writer may not use the camera. System Settings, Privacy & Security, Camera."); return }
                self?.start()
            }
        }
        required init?(coder: NSCoder) { nil }

        private func say(_ words: String) { note.stringValue = words; needsLayout = true }

        private func start() {
            guard isWanted else { return }
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { say("There is no camera here."); return }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(eye, queue: work)
            session.addInput(input)
            if session.canAddOutput(output) { session.addOutput(output) }
            let picture = AVCaptureVideoPreviewLayer(session: session)
            picture.videoGravity = .resizeAspectFill; picture.frame = bounds; picture.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer?.addSublayer(picture)
            run(true)
        }

        private func run(_ isOn: Bool) {
            nonisolated(unsafe) let session = session
            work.async { if isOn { session.startRunning() } else { session.stopRunning() } }
        }
        func stop() { isWanted = false; eye.onFound = nil; run(false) }
        override func layout() { super.layout(); note.frame = NSRect(x: 20, y: bounds.midY - 30, width: max(0, bounds.width - 40), height: 60) }
    }

    /// Looks at a few pictures a second, away from the main thread.
    final class Eye: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable (String) -> Void)?, last = 0.0
        var onFound: (@Sendable (String) -> Void)? { get { lock.withLock { handler } } set { lock.withLock { handler = newValue } } }

        func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - last > 0.25, let picture = CMSampleBufferGetImageBuffer(buffer) else { return }
            last = now
            guard let words = SquareReader.read(VNImageRequestHandler(cvPixelBuffer: picture)) else { return }
            onFound?(words)
        }
    }

    func makeNSView(context: Context) -> Screen { Screen(onFound) }
    func updateNSView(_ view: Screen, context: Context) {}
    static func dismantleNSView(_ view: Screen, coordinator: ()) { view.stop() }
}
