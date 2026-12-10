// The app delegate: owns the window, the capture session, the frame pipeline and the draw thread. The work
// is split across extensions in Capture.swift, FramePipeline.swift, DisplayLoop.swift and Diagnostics.swift.

import AppKit
import AVFoundation

/// The window's content view; forwards key presses to the controller.
final class VideoView: NSView {
    var onKeyDown: ((NSEvent) -> Bool)?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }
}

final class AppController: NSObject, NSApplicationDelegate {
    let session = AVCaptureSession()
    let sessionQueue = DispatchQueue(label: "framegen.session")
    let frameQueue = DispatchQueue(label: "framegen.frames", qos: .userInteractive)
    let deliveryQueue = DispatchQueue(label: "framegen.delivery", qos: .userInteractive)
    let loadQueue = DispatchQueue(label: "framegen.load")
    let logQueue = DispatchQueue(label: "framegen.log", qos: .utility)
    /// Protects `stats`, `pendingDeliveries` and `lastPresentationTime`.
    let lock = NSLock()
    var stats = Stats()

    var window: NSWindow!
    var videoView: VideoView!
    let renderer = Renderer()
    var noticeLabel: NSTextField!
    var infoPanel: NSTextField!
    var device: AVCaptureDevice?
    var mode: CaptureMode?
    var audioName = "No audio"
    var audioOutput: AVCaptureAudioPreviewOutput?
    var volume: Float = 1
    var isMuted = false
    var activity: NSObjectProtocol?

    // Classification state. Only the frame queue touches it.
    var cadence = Cadence()
    var lastSample: LumaSample?
    var lastFrameTime = 0.0
    var lastFrameArrival = 0.0
    var lastFrameLuma = 0.0
    /// The luma the image had before it suddenly darkened, and how many frames ago that was.
    var lumaBeforeDrop = 0.0
    var framesSinceDrop = 0

    // Frame generation state. Only the delivery queue touches it, except `isGenerationEnabled`.
    var isGenerationEnabled = true
    var interpolator: FrameInterpolator?
    var isCreatingInterpolator = false
    var lastNewFrame: CVPixelBuffer?
    var lastNewFrameLuma = 0.0
    /// Sharpness of the last real frame that went through generation; zero while not yet measured.
    var lastNewFrameSharpness = 0.0
    /// Below this fraction of the real frames' sharpness, a generated frame is not shown. Zero lets everything
    /// through, and that is how it stays: measured 2026-12-09, a normal generated frame has 0.5 to 0.8 of the
    /// real frame's sharpness (it averages out the card's noise), with no tail of blurred frames that a limit
    /// could separate.
    var sharpnessLimit = 0.0
    /// Motion (square root of the change strength) above which no frame is generated. It was 8000 while the
    /// generator's green edges in camera turns went uncorrected; in turns that left most frames without a
    /// generated one, and the turn fell to 30 fps. With `BorderRepair`, generated frames looked good up to
    /// 11000 in play (2026-12-09), and a few artefacts in a turn were preferred to the stutter.
    var motionLimit = 12000.0
    /// Frames waiting in the delivery queue. Protected by `lock`.
    var pendingDeliveries = 0

    // Display queue state.
    var displayQueue: [DisplayImage] = []
    let displayLock = NSLock()
    /// Keeps one spare frame in the display queue at all times, so a frame that arrives one beat late (the card
    /// repeats frames, and the game drops below 30 fps) does not leave the display without a new image.
    /// Measured: on, 108 ms from frame arrival to screen and no repeated images; off, 93 ms and 4 to 5
    /// repeated images per minute. Starts off because the faster response was preferred in play.
    var isReserveEnabled = false
    /// Refills the reserve with one extra generated frame when it runs out (key E toggles it, for comparison).
    var isRefillEnabled = true
    /// Protected by `displayLock`, like the queue.
    var reserve = Reserve()

    // Draw thread state.
    var metalLink: CAMetalDisplayLink?
    var simpleLink: CADisplayLink?
    var drawThread: Thread?
    /// Draw path in use (index into `drawPaths`). Only the draw thread changes it.
    var drawPath = 0
    /// Draw path requested by the keyboard or the command file.
    var requestedDrawPath = 0
    /// Time the last image appeared on screen. Protected by `lock`.
    var lastPresentationTime = 0.0
    var videoSize = CGSize(width: 1920, height: 1080)
    // Only the draw thread touches these two.
    var lastShownFrame: CVPixelBuffer?
    var lastTickTime = 0.0

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        // Keeps the display from sleeping and tells the system that latency matters.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .userInitiated, .latencyCritical],
            reason: "Playing through the capture card")

        // When macOS loses and finds the TV again (failing cable, adapter or hub), the display goes dark for an
        // instant. The log shows whether a black flash came from that.
        CGDisplayRegisterReconfigurationCallback({ _, flags, context in
            guard let context, !flags.contains(.beginConfigurationFlag) else { return }
            var partial = Stats()
            partial.events = ["Display reconfigured by the system (\(flags.rawValue))"]
            Unmanaged<AppController>.fromOpaque(context).takeUnretainedValue().accumulate(partial)
        }, Unmanaged.passUnretained(self).toOpaque())

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(logVisibilityChange), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(reevaluateDevices), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        center.addObserver(self, selector: #selector(reevaluateDevices), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)

        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.secondElapsed() }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, NSApp.isActive, self.window.styleMask.contains(.fullScreen) else { return }
            NSCursor.setHiddenUntilMouseMoves(true)
        }

        if arguments.diagnosticsFile != nil { infoPanel.isHidden = false }
        showNotice("Requesting permission to use the capture card…")
        AVCaptureDevice.requestAccess(for: .video) { videoGranted in
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async {
                    if videoGranted {
                        self.reevaluateDevices()
                    } else {
                        self.showNotice("No camera permission.\nAllow FrameGen in System Settings > Privacy & Security > Camera.")
                    }
                }
            }
        }
    }

    @objc func logVisibilityChange() {
        var partial = Stats()
        partial.events = [window.occlusionState.contains(.visible) ? "Window visible again" : "Window hidden"]
        accumulate(partial)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    // MARK: Window

    func buildMenu() {
        let menuBar = NSMenu()
        let item = NSMenuItem()
        menuBar.addItem(item)
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit FrameGen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = menu
        NSApp.mainMenu = menuBar
    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "FrameGen"
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary]
        window.center()

        videoView = VideoView(frame: window.contentLayoutRect)
        videoView.wantsLayer = true
        videoView.layer?.backgroundColor = NSColor.black.cgColor
        videoView.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }

        if let renderer { videoView.layer?.addSublayer(renderer.layer) }

        noticeLabel = makeLabel(fontSize: 20)
        noticeLabel.alignment = .center
        videoView.addSubview(noticeLabel)
        infoPanel = makeLabel(fontSize: 13)
        infoPanel.isHidden = true
        videoView.addSubview(infoPanel)
        NSLayoutConstraint.activate([
            noticeLabel.centerXAnchor.constraint(equalTo: videoView.centerXAnchor),
            noticeLabel.centerYAnchor.constraint(equalTo: videoView.centerYAnchor),
            noticeLabel.widthAnchor.constraint(lessThanOrEqualTo: videoView.widthAnchor, constant: -40),
            infoPanel.leadingAnchor.constraint(equalTo: videoView.leadingAnchor, constant: 12),
            infoPanel.topAnchor.constraint(equalTo: videoView.topAnchor, constant: 12),
        ])

        window.contentView = videoView
        // With a TV or monitor connected to the Mac, the video opens there instead of on the laptop display.
        let external = NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return false }
            return CGDisplayIsBuiltin(number) == 0
        }
        if let area = external?.frame {
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(videoView)
        videoView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(fitVideo), name: NSView.frameDidChangeNotification, object: videoView)
        center.addObserver(self, selector: #selector(fitVideo), name: NSWindow.didChangeBackingPropertiesNotification, object: window)
        center.addObserver(self, selector: #selector(fitVideo), name: NSWindow.didChangeScreenNotification, object: window)
        fitVideo()
        startDrawThread()
        NSApp.activate(ignoringOtherApps: true)
        window.toggleFullScreen(nil)
    }

    func makeLabel(fontSize: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .monospacedSystemFont(ofSize: fontSize, weight: .medium)
        label.textColor = .white
        label.drawsBackground = true
        label.backgroundColor = NSColor.black.withAlphaComponent(0.6)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    func showNotice(_ text: String?) {
        noticeLabel.stringValue = text ?? ""
        noticeLabel.isHidden = text == nil
    }

    @objc func fitVideo() {
        renderer?.fit(in: videoView.bounds, scale: window.backingScaleFactor, videoSize: videoSize)
    }

    // MARK: Keyboard

    func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // Esc leaves full screen.
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            return true
        case 126: adjustVolume(by: 0.1); return true
        case 125: adjustVolume(by: -0.1); return true
        default: break
        }
        return runCommand(event.charactersIgnoringModifiers?.lowercased() ?? "")
    }

    /// Runs the setting bound to a key. The diagnostics command file calls this too.
    func runCommand(_ key: String) -> Bool {
        switch key {
        case "f": window.toggleFullScreen(nil)
        case "g": isGenerationEnabled.toggle()
        case "r": renderer?.isUpscalingEnabled.toggle()
        case "s": isReserveEnabled.toggle()
        case "e": isRefillEnabled.toggle()
        case "d": switchDrawPath()
        case "]": if let renderer { renderer.shadowExponent = max(0.5, renderer.shadowExponent - 0.05) }
        case "[": if let renderer { renderer.shadowExponent = min(1.2, renderer.shadowExponent + 0.05) }
        case "0": renderer?.shadowExponent = 1
        case "i": infoPanel.isHidden.toggle()
        case "m": isMuted.toggle(); audioOutput?.volume = isMuted ? 0 : volume
        case "q": NSApp.terminate(nil)
        default: return false
        }
        return true
    }

    func adjustVolume(by step: Float) {
        volume = max(0, min(1, volume + step))
        isMuted = false
        audioOutput?.volume = volume
    }
}
