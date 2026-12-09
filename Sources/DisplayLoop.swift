// Draw thread: pulls one image from the display queue per display refresh and hands it to the renderer.

import AppKit

extension AppController: CAMetalDisplayLinkDelegate {
    /// One way of syncing drawing with the display's refreshes.
    struct DrawPath {
        let name: String
        /// False: the system hands over the drawable on every refresh, with a scheduled presentation time.
        /// True: the app is only told about the refresh, takes the drawable and presents immediately.
        let isSimple: Bool
    }

    /// Measured 2026-12-09, with the TV mirrored, from drawing to the image appearing on screen:
    /// - Metal: 49 ms (three refreshes), always, with images on the beat.
    /// - Simple: 33 ms during the first 17 s, with images on the beat, and 50 ms after the window was hidden
    ///   and shown again; it never went back to 33 ms. Kept as an experiment until the reason is known.
    /// Tested and discarded: presenting without waiting for the refresh (33 ms sometimes, but 82 back-to-back
    /// images and 169 gaps per minute), two drawables instead of three, and a drawable opened for reading
    /// (no difference).
    static let drawPaths = [
        DrawPath(name: "metal", isSimple: false),
        DrawPath(name: "simple", isSimple: true),
    ]

    /// Drawing runs on its own thread. On the main thread, any window work (such as updating the panel every
    /// second) delayed drawing and made the display skip a frame.
    func startDrawThread() {
        let thread = Thread { [weak self] in
            // The port keeps this thread's run loop alive in the instant when one display link is gone and the
            // next has not been added yet.
            RunLoop.current.add(Port(), forMode: .default)
            self?.startDisplayLink(path: 0)
            RunLoop.current.run()
        }
        thread.name = "framegen.draw"
        thread.qualityOfService = .userInteractive
        drawThread = thread
        thread.start()
    }

    /// Asks the draw thread to switch to another draw path; with no index, it moves to the next one.
    func switchDrawPath(to path: Int? = nil) {
        guard let drawThread else { return }
        let count = AppController.drawPaths.count
        requestedDrawPath = ((path ?? requestedDrawPath + 1) % count + count) % count
        perform(#selector(applyRequestedDrawPath), on: drawThread, with: nil, waitUntilDone: false)
    }

    @objc func applyRequestedDrawPath() { startDisplayLink(path: requestedDrawPath) }

    /// Starts the chosen draw path. Call only from the draw thread.
    func startDisplayLink(path index: Int) {
        guard let renderer else { return }
        let path = AppController.drawPaths[index]
        metalLink?.invalidate()
        metalLink = nil
        simpleLink?.invalidate()
        simpleLink = nil
        lastTickTime = 0
        // The view belongs to the main thread, so the simple display link is created there and runs here.
        var newLink: CADisplayLink?
        if path.isSimple {
            DispatchQueue.main.sync {
                newLink = self.videoView.displayLink(target: self, selector: #selector(self.simpleDisplayLinkFired(_:)))
            }
        }
        if let newLink {
            newLink.add(to: .current, forMode: .default)
            simpleLink = newLink
        } else {
            let link = CAMetalDisplayLink(metalLayer: renderer.layer)
            link.delegate = self
            link.preferredFrameLatency = 1
            link.add(to: .current, forMode: .default)
            metalLink = link
        }
        drawPath = index
    }

    /// Metal path: called on every display refresh, already with the drawable.
    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        drawTick(to: update.drawable)
    }

    /// Simple path: called on every display refresh; the drawable is requested here.
    @objc func simpleDisplayLinkFired(_ link: CADisplayLink) {
        guard let renderer, let drawable = renderer.layer.nextDrawable() else { return }
        drawTick(to: drawable)
    }

    /// Shows the next image in the queue, one per display refresh (60 times per second).
    func drawTick(to drawable: CAMetalDrawable) {
        var partial = Stats()
        let now = CACurrentMediaTime()
        if lastTickTime > 0, now - lastTickTime > 0.042 {
            partial.events.append("Display stalled \(Int((now - lastTickTime) * 1000)) ms")
        }
        lastTickTime = now
        displayLock.lock()
        let next = displayQueue.isEmpty ? nil : displayQueue.removeFirst()
        partial.queueSurplus = displayQueue.count
        // The reserve controller sees the surplus on every pull and asks to trim whatever exceeds it.
        reserve.isEnabled = isReserveEnabled
        let trimmed = min(reserve.recordPull(remaining: displayQueue.count), displayQueue.count)
        displayQueue.removeFirst(trimmed)
        displayLock.unlock()
        partial.dropped = trimmed
        if let next, let renderer {
            let size = CGSize(width: CVPixelBufferGetWidth(next.frame), height: CVPixelBufferGetHeight(next.frame))
            if size != videoSize {
                videoSize = size
                DispatchQueue.main.async { self.fitVideo() }
            }
            if next.isCaptured { partial.queueLatency.record(now - next.arrival) }
            renderer.draw(next.frame, to: drawable) { [weak self] presentedTime in
                // The system returns zero when the image never made it to the screen.
                guard let self, presentedTime > now else { return }
                var measurements = self.checkPresentationPacing(presentedTime)
                measurements.drawLatency.record(presentedTime - now)
                if next.isCaptured { measurements.totalLatency.record(presentedTime - next.arrival) }
                self.accumulate(measurements)
            }
            lastShownFrame = next.frame
            partial.shown = 1
        } else {
            // Without a new frame, the previous image is drawn again. Leaving the refresh without any drawing
            // hands the system the decision of what to show, and on the TV that can come out as a flash.
            if let lastShownFrame, let renderer {
                renderer.draw(lastShownFrame, to: drawable) { [weak self] presentedTime in
                    guard let self, presentedTime > now else { return }
                    self.accumulate(self.checkPresentationPacing(presentedTime))
                }
            }
            partial.emptyRefreshes = 1
        }
        accumulate(partial)
    }

    /// Checks that the image appeared one display refresh after the previous one (16.7 ms at 60 Hz).
    func checkPresentationPacing(_ presentedTime: CFTimeInterval) -> Stats {
        var measurements = Stats()
        lock.lock()
        let interval = presentedTime - lastPresentationTime
        if lastPresentationTime > 0, interval < 1 {
            if interval < 0.010 { measurements.backToBackPresentations = 1 }
            if interval > 0.025 { measurements.gappedPresentations = 1 }
        }
        lastPresentationTime = presentedTime
        lock.unlock()
        return measurements
    }
}
