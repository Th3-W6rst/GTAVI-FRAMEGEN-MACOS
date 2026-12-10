// Per-second statistics: the info panel, the diagnostics log and the diagnostics command file.

import AppKit

/// An accumulated time measurement, for the average and the worst case of each second.
struct Timing {
    var sum = 0.0
    var count = 0
    var worst = 0.0

    mutating func record(_ seconds: Double) {
        sum += seconds
        count += 1
        worst = max(worst, seconds)
    }

    mutating func merge(_ other: Timing) {
        sum += other.sum
        count += other.count
        worst = max(worst, other.worst)
    }

    /// Average in milliseconds, with one decimal.
    var averageText: String { count == 0 ? "-" : String(format: "%.1f", sum / Double(count) * 1000) }
    var worstText: String { count == 0 ? "-" : String(format: "%.1f", worst * 1000) }
}

/// Counters and measurements gathered over one second. Each queue fills a partial copy and adds it with
/// `AppController.accumulate(_:)`.
struct Stats {
    var arrived = 0
    var newFrames = 0
    var generated = 0
    var shown = 0
    var failures = 0
    /// Frames the card sent repeated, identical to the previous one.
    var repeated = 0
    /// Display refreshes with no new image in the queue.
    var emptyRefreshes = 0
    /// Surplus images trimmed from the display queue.
    var dropped = 0
    /// Extra generated frames made to refill the display queue's reserve.
    var refilled = 0
    /// Sum of the images left in the display queue after each pull.
    var queueSurplus = 0
    var generationTime = 0.0
    var rhythm = ""
    var lumaLevels = ""
    var changes: [Int] = []
    /// Measured stalls, each with the stage where it happened and how long it lasted.
    var events: [String] = []
    // Latency measured inside the Mac, stage by stage.
    /// From the time the system stamps on the card's frame until it reaches the app.
    var captureLatency = Timing()
    /// From the real frame's arrival at the app until it is drawn (generation, generated frame ahead and reserve).
    var queueLatency = Timing()
    /// From drawing until the image appears on screen, according to the system.
    var drawLatency = Timing()
    /// From the real frame's arrival at the app until it appears on screen: the sum of the two above.
    var totalLatency = Timing()
    /// Images that appeared off the display's beat: right after the previous one (which was never seen) or
    /// with a one-refresh gap before them. With drawing on time, both counts stay at zero.
    var backToBackPresentations = 0
    var gappedPresentations = 0
    /// Generated frames by sharpness band relative to the real ones: below 0.3, then in steps of 0.1, up to 0.9 or more.
    var generatedSharpnessBands = [Int](repeating: 0, count: 8)
    /// Generated frames left out for coming out blurred.
    var blurred = 0
    /// The least sharp generated frame of the second and the motion of the frame it came from (square root of
    /// the change strength).
    var worstSharpness = 9.0
    var worstSharpnessMotion = 0.0
    /// Game frames left without a generated frame because the motion was too large for the generator.
    var tooFast = 0
    /// Blocks of the generated frames whose colour `BorderRepair` corrected.
    var repairedBlocks = 0
}

extension AppController {
    func accumulate(_ partial: Stats) {
        lock.lock()
        stats.arrived += partial.arrived
        stats.newFrames += partial.newFrames
        stats.generated += partial.generated
        stats.shown += partial.shown
        stats.failures += partial.failures
        stats.repeated += partial.repeated
        stats.emptyRefreshes += partial.emptyRefreshes
        stats.dropped += partial.dropped
        stats.refilled += partial.refilled
        stats.queueSurplus += partial.queueSurplus
        stats.generationTime += partial.generationTime
        stats.rhythm += partial.rhythm
        if !partial.lumaLevels.isEmpty { stats.lumaLevels = partial.lumaLevels }
        stats.changes += partial.changes
        stats.events += partial.events
        stats.captureLatency.merge(partial.captureLatency)
        stats.queueLatency.merge(partial.queueLatency)
        stats.drawLatency.merge(partial.drawLatency)
        stats.totalLatency.merge(partial.totalLatency)
        stats.backToBackPresentations += partial.backToBackPresentations
        stats.gappedPresentations += partial.gappedPresentations
        for i in 0..<stats.generatedSharpnessBands.count {
            stats.generatedSharpnessBands[i] += partial.generatedSharpnessBands[i]
        }
        stats.blurred += partial.blurred
        stats.tooFast += partial.tooFast
        stats.repairedBlocks += partial.repairedBlocks
        if partial.worstSharpness < stats.worstSharpness {
            stats.worstSharpness = partial.worstSharpness
            stats.worstSharpnessMotion = partial.worstSharpnessMotion
        }
        lock.unlock()
    }

    /// Called once per second on the main thread: takes the second's statistics, then runs the command file,
    /// writes the log line and refreshes the panel.
    func secondElapsed() {
        lock.lock(); let s = stats; stats = Stats(); lock.unlock()
        let averageGeneration = s.generated > 0 ? s.generationTime / Double(s.generated) * 1000 : 0
        if let file = arguments.diagnosticsFile {
            runCommandFile(file + ".command")
            appendLogLine(s, averageGeneration: averageGeneration, to: file)
        }
        updatePanel(s, averageGeneration: averageGeneration)
    }

    /// Runs and deletes the command file: each word is a key, `draw=N`, `sharpness=X`, `motion=X` or `dump`.
    func runCommandFile(_ path: String) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: path)
        for command in text.split(whereSeparator: { $0.isWhitespace }).map({ $0.lowercased() }) {
            if command.hasPrefix("draw="), let index = Int(command.dropFirst(5)) {
                switchDrawPath(to: index)
            } else if command.hasPrefix("sharpness="), let limit = Double(command.dropFirst(10)) {
                sharpnessLimit = limit
            } else if command.hasPrefix("motion="), let limit = Double(command.dropFirst(7)) {
                motionLimit = limit
            } else if command == "dump" {
                deliveryQueue.async { FrameDump.shared?.restart() }
            } else if command != "q" {
                _ = runCommand(command)
            }
        }
    }

    func appendLogLine(_ s: Stats, averageGeneration: Double, to file: String) {
        func onOff(_ value: Bool) -> String { value ? "on" : "off" }
        let queueAverage = String(format: "%.2f", Double(s.queueSurplus) / Double(max(1, s.shown + s.emptyRefreshes)))
        let worstSharpness = s.worstSharpness > 8 ? "-" : String(format: "%.2f", s.worstSharpness)
        let fields = [
            mode?.description ?? "No capture card",
            "Arrived \(s.arrived)",
            "New \(s.newFrames)",
            "Generated \(s.generated)",
            "Shown \(s.shown)",
            "Failures \(s.failures)",
            "Repeated \(s.repeated)",
            "Empty \(s.emptyRefreshes)",
            "Dropped \(s.dropped)",
            "Refilled \(s.refilled)",
            "Settings generation \(onOff(isGenerationEnabled)), reserve \(onOff(isReserveEnabled)), refill \(onOff(isRefillEnabled)), MetalFX \(onOff(renderer?.isUpscalingEnabled == true)), sound \(isMuted ? "muted" : "\(Int(volume * 100))%")",
            "Queue \(queueAverage)",
            "Draw \(AppController.drawPaths[drawPath].name)",
            "Latency in ms: capture \(s.captureLatency.averageText), queue \(s.queueLatency.averageText), draw→screen \(s.drawLatency.averageText), arrival→screen \(s.totalLatency.averageText) (worst \(s.totalLatency.worstText))",
            "Generated sharpness by band (<0.3 to ≥0.9): \(s.generatedSharpnessBands.map(String.init).joined(separator: " ")), worst \(worstSharpness) with motion \(Int(s.worstSharpnessMotion)), limit \(String(format: "%.2f", sharpnessLimit)), blurred \(s.blurred)",
            "Too fast to generate: \(s.tooFast), limit \(Int(motionLimit))",
            "Edge blocks repaired: \(s.repairedBlocks)",
            "Off beat: back-to-back \(s.backToBackPresentations), with gap \(s.gappedPresentations)",
            "Generation \(String(format: "%.1f", averageGeneration)) ms",
            renderer?.summary ?? "No Metal",
            s.lumaLevels,
            "Events \(s.events.joined(separator: "; "))",
            "Rhythm \(s.rhythm)",
            "Changes \(s.changes.map(String.init).joined(separator: ","))",
        ]
        let line = fields.joined(separator: " | ") + "\n"
        logQueue.async {
            if let handle = FileHandle(forWritingAtPath: file) {
                handle.seekToEndOfFile(); handle.write(line.data(using: .utf8)!); handle.closeFile()
            } else {
                FileManager.default.createFile(atPath: file, contents: line.data(using: .utf8))
            }
        }
    }

    func updatePanel(_ s: Stats, averageGeneration: Double) {
        guard !infoPanel.isHidden else { return }
        guard let device, let mode else { infoPanel.stringValue = " No capture card "; return }
        let sound = isMuted ? "Muted" : "\(Int(volume * 100))%"
        let generation = !isGenerationEnabled ? "Off" : (interpolator == nil ? "Loading…" : "On")
        let queueAverage = String(format: "%.1f", Double(s.queueSurplus) / Double(max(1, s.shown + s.emptyRefreshes)))
        let shadows = Int(((1 - (renderer?.shadowExponent ?? 1)) * 100).rounded())
        infoPanel.stringValue = """
         Capture card: \(device.localizedName) · \(mode)
         Game frames: \(s.newFrames) per second
         Generated frames: \(s.generated) per second (\(String(format: "%.1f", averageGeneration)) ms each)
         Frames on screen: \(s.shown) per second
         Frames repeated by the card: \(s.repeated) per second
         Frame generation: \(generation)
         Reserve against delays: \(isReserveEnabled ? "On, +17 ms latency" : "Off") (key S) · Refill: \(isRefillEnabled ? "On" : "Off") (key E)
         Display queue: \(queueAverage) images on average · Refilled: \(s.refilled) · Dropped: \(s.dropped) · No new image: \(s.emptyRefreshes)
         Mac latency: \(s.totalLatency.averageText) ms from frame arrival to screen (capture \(s.captureLatency.averageText), queue \(s.queueLatency.averageText), draw \(s.drawLatency.averageText)) · Draw path: \(AppController.drawPaths[drawPath].name) (key D)
         Image: \(renderer?.summary ?? "Metal unavailable")
         Shadows: \(shadows)% brighter ([ and ] keys, 0 resets)
         Audio: \(audioName) · Volume: \(sound)
         Keys: G generation · S reserve · E refill · D draw path · R MetalFX upscaling · F full screen · I panel · M mute · ↑↓ volume · Q quit
        """
    }
}
