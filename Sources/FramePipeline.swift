// Frame pipeline: generates the in-between frames on the delivery queue and fills the display queue.

import AppKit

/// An image waiting in the display queue.
struct DisplayImage {
    let frame: CVPixelBuffer
    /// Time the capture card frame this image came from arrived at the app.
    let arrival: Double
    /// The frame came from the capture card, not from the generator.
    let isCaptured: Bool
}

extension AppController {
    /// Sends the frame to the display through the delivery queue, which first generates the requested frames.
    /// Capture does not wait for generation: when it did, the system dropped the frames that arrived meanwhile.
    func dispatch(_ frame: CVPixelBuffer, luma: Double, generatedCount: Int, arrival: Double, motion: Double = 0) {
        lock.lock()
        pendingDeliveries += 1
        // With more than one frame ahead, generation is not keeping up: this one goes without a generated frame.
        let isBehind = pendingDeliveries > 2
        lock.unlock()
        deliveryQueue.async {
            var partial = Stats()
            var ready: [DisplayImage] = []
            var generatedCount = generatedCount
            var frameSharpness = 0.0
            if generatedCount == 1, self.isRefillEnabled {
                // The reserve is gone: if this frame is calm, it gets one extra generated frame, which refills
                // the reserve without the display repeating an image.
                self.displayLock.lock()
                let refill = self.reserve.requestExtraFrame(motion: motion)
                self.displayLock.unlock()
                if refill { generatedCount = 2; partial.refilled = 1 }
            }
            if generatedCount > 0 {
                let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
                if self.interpolator?.width != width || self.interpolator?.height != height {
                    self.prepareInterpolator(width: width, height: height)
                }
                if isBehind {
                    partial.events.append("Generation skipped")
                } else if let previous = self.lastNewFrame, let interpolator = self.interpolator,
                          interpolator.width == width, interpolator.height == height {
                    let start = CACurrentMediaTime()
                    let darker = min(luma, self.lastNewFrameLuma)
                    if self.lastNewFrameSharpness == 0 { self.lastNewFrameSharpness = sharpness(of: previous) }
                    frameSharpness = sharpness(of: frame)
                    let realSharpness = min(frameSharpness, self.lastNewFrameSharpness)
                    // The first generated frame sits halfway between the previous frame and this one. The second
                    // sits between the first and this one. The generator is only fast at the midpoint (12 ms);
                    // thirds, which would give equal steps, cost three times as much and do not fit in time.
                    var source = previous
                    for number in 1...generatedCount {
                        guard let generated = interpolator.middleFrame(between: source, and: frame) else {
                            partial.failures += 1
                            break
                        }
                        // The generated frame must have luma similar to the two real ones. If the generator
                        // returns a dark frame, it is not shown: it would appear as a black flash.
                        if darker > 24 {
                            let generatedLuma = LumaSample(generated).averageLuma
                            if generatedLuma < darker * 0.6 {
                                partial.events.append("Dark generated frame: \(Int(generatedLuma)) between \(Int(self.lastNewFrameLuma)) and \(Int(luma))")
                                partial.failures += 1
                                break
                            }
                        }
                        // In a camera turn the generator tints the edges green: see BorderRepair.
                        if motion >= BorderRepair.minimumMotion * BorderRepair.minimumMotion {
                            partial.repairedBlocks += BorderRepair.repair(generated, between: source, and: frame)
                        }
                        // Washed-out generated frame: the generator lost track of the motion (fast camera pan).
                        // Better for the display to repeat the previous image for one refresh than to show the blur.
                        let fraction = realSharpness > 0 ? sharpness(of: generated) / realSharpness : 1
                        partial.generatedSharpnessBands[min(7, max(0, Int(fraction * 10) - 2))] += 1
                        if fraction < partial.worstSharpness {
                            partial.worstSharpness = fraction
                            partial.worstSharpnessMotion = motion.squareRoot()
                        }
                        FrameDump.shared?.save(previous: source, generated: generated, current: frame, motion: motion,
                                               sharpness: fraction)
                        if fraction < self.sharpnessLimit {
                            partial.blurred += 1
                            break
                        }
                        partial.generated += 1
                        source = generated
                        // With another one still to make, this one goes to the queue now: the display needs it first.
                        let image = DisplayImage(frame: generated, arrival: arrival, isCaptured: false)
                        if number < generatedCount { self.enqueueForDisplay([image]) } else { ready.append(image) }
                    }
                    partial.generationTime = CACurrentMediaTime() - start
                    let perFrame = partial.generationTime / Double(max(1, partial.generated + partial.failures))
                    if perFrame > 0.025 { partial.events.append("Generation took \(Int(perFrame * 1000)) ms") }
                }
            }
            if generatedCount == 0, let previous = self.lastNewFrame {
                FrameDump.shared?.save(previous: previous, generated: nil, current: frame, motion: motion,
                                       sharpness: nil, note: "not-generated")
            }
            self.lastNewFrame = frame
            self.lastNewFrameLuma = luma
            self.lastNewFrameSharpness = frameSharpness
            // The last generated frame and the real one enter the queue together; the display pulls one per refresh.
            self.enqueueForDisplay(ready + [DisplayImage(frame: frame, arrival: arrival, isCaptured: true)])
            self.lock.lock(); self.pendingDeliveries -= 1; self.lock.unlock()
            self.accumulate(partial)
        }
    }

    func enqueueForDisplay(_ images: [DisplayImage]) {
        displayLock.lock()
        displayQueue += images
        // With the window hidden the display pulls nothing; without this limit the queue would grow forever.
        while displayQueue.count > 6 { displayQueue.removeFirst() }
        displayLock.unlock()
    }

    /// The model takes more than a second to load; meanwhile the video goes on without generation.
    func prepareInterpolator(width: Int, height: Int) {
        guard !isCreatingInterpolator else { return }
        isCreatingInterpolator = true
        loadQueue.async {
            let created = FrameInterpolator(width: width, height: height)
            self.deliveryQueue.async {
                self.interpolator = created
                self.isCreatingInterpolator = created == nil // If it failed, do not retry on every frame.
            }
        }
    }
}
