import SwiftUI
import AVFoundation
import AppKit

/// A live camera QR-code scanner. Calls `onScan` with the decoded payload.
/// Shows a live preview and handles no-camera / no-permission gracefully.
struct CameraScannerView: NSViewRepresentable {
    @Environment(Loc.self) private var loc
    var onScan: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    func makeNSView(context: Context) -> ScannerNSView {
        let view = ScannerNSView(messages: .init(
            starting: loc("Starting camera…"),
            noCamera: loc("No camera found"),
            denied: loc("Camera permission denied. Enable it in System Settings → Privacy → Camera.")
        ))
        view.coordinator = context.coordinator
        view.start()
        return view
    }

    func updateNSView(_ nsView: ScannerNSView, context: Context) {}

    static func dismantleNSView(_ nsView: ScannerNSView, coordinator: Coordinator) {
        coordinator.active = false
        nsView.stop()
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        private nonisolated(unsafe) let onScan: (String) -> Void
        var active = true
        private var lastScan: String?
        private var lastScanTime: Date = .distantPast

        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            // Delegate is set to .main queue, so we're already on the main thread.
            guard active else { return }
            for obj in metadataObjects {
                if let qr = obj as? AVMetadataMachineReadableCodeObject,
                   qr.type == .qr, let value = qr.stringValue, !value.isEmpty {
                    // Debounce: ignore the same code for 2 seconds.
                    let now = Date()
                    if value == lastScan && now.timeIntervalSince(lastScanTime) < 2 { return }
                    lastScan = value
                    lastScanTime = now
                    onScan(value)
                    return
                }
            }
        }
    }
}

/// Hosts the AVCaptureVideoPreviewLayer and owns the capture session.
final class ScannerNSView: NSView {
    struct Messages {
        let starting: String
        let noCamera: String
        let denied: String
    }

    weak var coordinator: CameraScannerView.Coordinator?
    private let messages: Messages
    private let capture = ScannerCapture()
    private var startTask: Task<Void, Never>?
    private var preview: AVCaptureVideoPreviewLayer?
    private var statusLayer: CATextLayer?

    enum Status {
        case starting
        case noCamera
        case denied
        case running
    }

    init(messages: Messages) {
        self.messages = messages
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        setupStatusLayer()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: - Status overlay

    private func setupStatusLayer() {
        let tl = CATextLayer()
        tl.string = messages.starting
        tl.fontSize = 13
        tl.foregroundColor = NSColor.white.cgColor
        tl.alignmentMode = .center
        tl.isWrapped = true
        tl.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        tl.frame = CGRect(x: 16, y: bounds.midY - 22, width: max(0, bounds.width - 32), height: 44)
        layer?.addSublayer(tl)
        statusLayer = tl
    }

    private func setStatus(_ status: Status) {
        switch status {
        case .starting: statusLayer?.string = messages.starting
        case .noCamera: statusLayer?.string = messages.noCamera
        case .denied:   statusLayer?.string = messages.denied
        case .running:  statusLayer?.string = ""
        }
        statusLayer?.isHidden = status == .running
    }

    // MARK: - Camera lifecycle

    func start() {
        setStatus(.starting)
        startTask = Task { [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled, let self else { return }
            guard granted else { setStatus(.denied); return }
            let preview = capture.makePreview(delegate: coordinator)
            preview.videoGravity = .resizeAspectFill
            preview.frame = bounds
            layer?.insertSublayer(preview, below: statusLayer)
            self.preview = preview
            let running = await capture.start()
            guard !Task.isCancelled else { return }
            setStatus(running ? .running : .noCamera)
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        capture.stop()
        preview?.removeFromSuperlayer()
        preview = nil
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        preview?.frame = bounds
        statusLayer?.frame = CGRect(x: 16, y: bounds.midY - 22, width: max(0, bounds.width - 32), height: 44)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // SwiftUI may assign the real bounds after configure() ran; update now.
        preview?.frame = bounds
        statusLayer?.frame = CGRect(x: 16, y: bounds.midY - 22, width: max(0, bounds.width - 32), height: 44)
    }
}

/// The preview and delegate are attached once on the main actor, before the
/// first operation. All subsequent session mutations use the same serial queue.
private final class ScannerCapture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.veil.app.camera", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let output = AVCaptureMetadataOutput()

    @MainActor
    func makePreview(delegate: CameraScannerView.Coordinator?) -> AVCaptureVideoPreviewLayer {
        output.setMetadataObjectsDelegate(delegate, queue: .main)
        return AVCaptureVideoPreviewLayer(session: session)
    }

    func start() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard configure(), !isStopped else {
                    continuation.resume(returning: false)
                    return
                }
                session.startRunning()
                continuation.resume(returning: session.isRunning)
            }
        }
    }

    private let lock = NSLock()
    private var stopped = false
    private var isStopped: Bool { lock.withLock { stopped } }

    private func configure() -> Bool {
        guard !isStopped, let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
        output.metadataObjectTypes = [.qr]
        return true
    }

    func stop() {
        lock.withLock { stopped = true }
        queue.async { [self] in
            output.setMetadataObjectsDelegate(nil, queue: nil)
            if session.isRunning { session.stopRunning() }
        }
    }
}
