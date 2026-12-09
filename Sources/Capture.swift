// Capture session: opens the card, receives its frames and classifies each one with the cadence.

import AppKit
import AVFoundation

extension AppController: AVCaptureVideoDataOutputSampleBufferDelegate {
    @objc func reevaluateDevices() {
        DispatchQueue.main.async {
            let devices = captureDevices()
            if let current = self.device, devices.contains(current), self.session.isRunning { return }
            guard let newDevice = devices.first else {
                self.stopCapture()
                self.showNotice("No capture card found.\nConnect the card to the Mac; the video opens automatically.")
                return
            }
            self.startCapture(with: newDevice)
        }
    }

    func stopCapture() {
        device?.unlockForConfiguration()
        device = nil
        mode = nil
        audioOutput = nil
        sessionQueue.async {
            self.session.stopRunning()
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            self.session.outputs.forEach { self.session.removeOutput($0) }
            self.session.commitConfiguration()
        }
        frameQueue.async {
            self.lastSample = nil
            self.cadence = Cadence()
            self.lastFrameTime = 0
            self.lastFrameArrival = 0
            self.lastFrameLuma = 0
            self.lumaBeforeDrop = 0
            self.deliveryQueue.async {
                self.lastNewFrame = nil
                self.displayLock.lock(); self.displayQueue = []; self.displayLock.unlock()
            }
        }
    }

    func startCapture(with newDevice: AVCaptureDevice) {
        stopCapture()
        guard let chosen = bestCaptureMode(of: newDevice, requested: arguments.requestedMode) else {
            showNotice("The capture card \(newDevice.localizedName) reported no video modes.")
            return
        }
        device = newDevice
        mode = chosen
        let audio = audioDevice(matching: newDevice)
        audioName = audio?.localizedName ?? "No audio"
        let audioPreview = AVCaptureAudioPreviewOutput()
        audioPreview.volume = isMuted ? 0 : volume
        audioOutput = audioPreview
        showNotice(nil)

        sessionQueue.async {
            do {
                self.session.beginConfiguration()
                let input = try AVCaptureDeviceInput(device: newDevice)
                guard self.session.canAddInput(input) else { throw NSError(domain: "FrameGen", code: 1) }
                self.session.addInput(input)
                // The configuration lock is kept on purpose: on macOS, releasing it lets the session change the chosen mode.
                try newDevice.lockForConfiguration()
                newDevice.activeFormat = chosen.format
                newDevice.activeVideoMinFrameDuration = chosen.frameRateRange.minFrameDuration
                newDevice.activeVideoMaxFrameDuration = chosen.frameRateRange.minFrameDuration

                // Frames arrive one by one, in the format the frame generator accepts.
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                ]
                output.setSampleBufferDelegate(self, queue: self.frameQueue)
                guard self.session.canAddOutput(output) else { throw NSError(domain: "FrameGen", code: 2) }
                self.session.addOutput(output)

                if let audio, let audioInput = try? AVCaptureDeviceInput(device: audio),
                   self.session.canAddInput(audioInput) {
                    self.session.addInput(audioInput)
                    if self.session.canAddOutput(audioPreview) { self.session.addOutput(audioPreview) }
                }
                self.session.commitConfiguration()
                self.session.startRunning()
            } catch {
                self.session.commitConfiguration()
                DispatchQueue.main.async {
                    self.showNotice("Could not open the capture card \(newDevice.localizedName).\n\(error.localizedDescription)\nClose other apps that may be using it (OBS, QuickTime, a browser).")
                }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let frame = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var partial = Stats()
        partial.arrived = 1
        defer { accumulate(partial) }

        // The console sends 60 images per second, but with the game at 30 every frame comes twice. The cadence
        // tells, from the change strength, whether that is the case and whether this frame is new or a duplicate.
        let frameTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        // One frame every 16.7 ms is normal. A jump in the frame time means the card stopped sending video; a
        // frame time on schedule with a late arrival means the Mac took long to deliver it.
        let arrival = CACurrentMediaTime()
        // The frame's timestamp is in the session clock; converted to the Mac's clock, it gives the time the
        // frame took from the system (USB and format conversion) to here. Latency inside the card is not included.
        let timestamp = CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                          from: session.synchronizationClock ?? CMClockGetHostTimeClock(),
                                          to: CMClockGetHostTimeClock()).seconds
        if arrival > timestamp, arrival - timestamp < 1 { partial.captureLatency.record(arrival - timestamp) }
        if lastFrameArrival > 0 {
            let jump = (frameTime - lastFrameTime) * 1000, wait = (arrival - lastFrameArrival) * 1000
            if jump > 25 { partial.events.append("Card skipped \(Int(jump)) ms") }
            else if wait > 42 { partial.events.append("Capture delayed \(Int(wait)) ms") }
        }
        lastFrameTime = frameTime
        lastFrameArrival = arrival
        let sample = LumaSample(frame)
        let hadPreviousSample = lastSample != nil
        let difference = lastSample.map { sample.difference(from: $0) } ?? (strength: 0.0, meanLumaChange: 255.0)
        lastSample = sample
        if arguments.diagnosticsFile != nil { partial.lumaLevels = sample.levelSummary }
        if hadPreviousSample, difference.strength < Cadence.exactRepeatThreshold { partial.repeated = 1 }
        // A black flash that already comes from the card: luma drops below half and comes back within three
        // frames. A drop that does not come back is a cut to a dark scene, and is not logged.
        let luma = sample.averageLuma
        if lumaBeforeDrop > 0 {
            framesSinceDrop += 1
            if luma > lumaBeforeDrop * 0.8 {
                partial.events.append("Card sent \(framesSinceDrop) dark frame(s)")
                lumaBeforeDrop = 0
            } else if framesSinceDrop >= 3 {
                lumaBeforeDrop = 0
            }
        } else if lastFrameLuma > 24, luma < lastFrameLuma * 0.5 {
            lumaBeforeDrop = lastFrameLuma
            framesSinceDrop = 0
        }
        lastFrameLuma = luma
        let reading = cadence.read(difference.strength)
        partial.rhythm = !reading.isGameAt30 ? "-" : (reading.isNewFrame ? "N" : ".")
        partial.changes = [Int(difference.strength.squareRoot())]

        // Without the alternation (60 fps menu, still screen) or with generation off, the image passes straight through.
        guard isGenerationEnabled, reading.isGameAt30 else {
            if difference.strength > 0 { partial.newFrames = 1 }
            dispatch(frame, luma: luma, generatedCount: 0, arrival: arrival)
            return
        }

        // Beat of the duplicate frame: there is nothing new to show.
        guard reading.isNewFrame else { return }
        partial.newFrames = 1
        // The cadence says how many generated frames fit: one at the normal pace, two when the game ran one
        // beat late. Nothing is generated on a scene cut: it would come out as a meaningless blend.
        // Nor in a camera pan that is too fast: there the generated frame comes out blurred, and it is better
        // for the display to repeat an image.
        let isTooFast = difference.strength > motionLimit * motionLimit
        if isTooFast, difference.meanLumaChange < 50 { partial.tooFast = 1 }
        dispatch(frame, luma: luma,
                 generatedCount: difference.meanLumaChange < 50 && !isTooFast ? reading.generatedFrameCount : 0,
                 arrival: arrival, motion: difference.strength)
    }

    /// A frame the system dropped because the previous one was still being handled.
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        var partial = Stats()
        partial.events = ["Capture dropped a frame"]
        accumulate(partial)
    }
}
