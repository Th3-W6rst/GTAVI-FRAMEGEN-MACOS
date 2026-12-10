// Clip mode: plays a video file through the same steps the app applies to the capture card's frames, with the
// app's own classifier (Sources/Cadence.swift), change measure (Sources/FrameAnalysis.swift), interpolator
// (Sources/FrameInterpolator.swift) and display queue controller (Sources/Reserve.swift), all compiled in.
//
// A 60 fps file is treated as a capture card recording: the cadence decides which frames are new. A file of
// 35 fps or less is treated as the game's own frames: every frame is new, each one stays two refreshes.

import AVFoundation
import CoreVideo
import Foundation

/// Decodes a video file to 1920x1080 420v IOSurface-backed frames (aspect fit, black bars if needed).
final class ClipReader {
    let frameRate: Double
    let size: CGSize
    let duration: Double
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let scaler = makeTransferSession()

    /// Opens the file and starts reading at `start` seconds, for `length` seconds (to the end when nil).
    init(path: String, start: Double, length: Double?) async throws {
        guard FileManager.default.fileExists(atPath: path) else { throw ReplayError("\(path) does not exist.") }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
            throw ReplayError("\(path) has no video track that AVFoundation can open. \(ClipReader.conversionHint)")
        }
        let (rate, size) = try await track.load(.nominalFrameRate, .naturalSize)
        frameRate = Double(rate)
        self.size = size
        duration = try await asset.load(.duration).seconds
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let end = length.map { min(duration, start + $0) } ?? duration
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60000),
                                       end: CMTime(seconds: end, preferredTimescale: 60000))
        guard reader.startReading() else {
            throw ReplayError("Could not decode \(path): \(reader.error?.localizedDescription ?? "unknown error"). \(ClipReader.conversionHint)")
        }
    }

    /// AVFoundation reads MOV and MP4 with H.264, HEVC (tagged hvc1) or ProRes, but not WebM or VP9, which is
    /// what many downloads use.
    static let conversionHint = "Convert it first, for example: ffmpeg -i in.webm -an -c:v libx264 -crf 12 -preset fast out.mp4"

    /// The next frame, copied (and scaled when needed) into a 1920x1080 420v buffer, with its time in seconds.
    func next() throws -> (frame: CVPixelBuffer, time: Double)? {
        guard let sample = output.copyNextSampleBuffer() else {
            if reader.status == .failed { throw ReplayError("Decoding failed: \(reader.error.map { "\($0)" } ?? "unknown error")") }
            return nil
        }
        guard let decoded = CMSampleBufferGetImageBuffer(sample) else { return try next() }
        let frame = makeBuffer(yuvPool)
        transfer(scaler, decoded, frame)
        tagBT709(frame)
        return (frame, CMSampleBufferGetPresentationTimeStamp(sample).seconds)
    }
}

struct ReplayError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// The app's path from a captured frame to the screen, with its default settings: generation on, reserve off,
/// refill on, sharpness limit 0 (nothing rejected for blur), motion limit 12000. Each step names the app code it
/// mirrors. The display pulls one image per 60 Hz refresh, right after the frame of that refresh is handled.
final class AppReplay {
    /// AppController.motionLimit's default; --motion-limit changes it.
    nonisolated(unsafe) static var motionLimit = 12000.0
    /// FramePipeline: no generation when the mean luma change says the scene cut.
    static let sceneCutLumaChange = 50.0
    /// FramePipeline: a generated frame darker than this fraction of the darker real frame is a black flash.
    static let darkFraction = 0.6
    static let darkCheckMinimumLuma = 24.0
    /// AppController.enqueueForDisplay: the queue never holds more than this.
    static let queueLimit = 6

    struct Image {
        let frame: CVPixelBuffer
        let kind: OutputWriter.Kind
        let inputFrame: Int
        let source: Int?
        var generationMS: Double? = nil
    }

    private let interpolator: FrameInterpolator
    private let writer: OutputWriter
    private let everyFrameIsNew: Bool
    private var cadence = Cadence()
    private var reserve = Reserve()
    private var lastSample: LumaSample?
    private var lastNewFrame: CVPixelBuffer?
    private var lastNewFrameLuma = 0.0
    private var lastNewSlot: Int?
    private var queue: [Image] = []
    private var lastShown: Image?
    private var currentSource: Int?
    private(set) var timings = Timings()
    private(set) var counts: [String: Int] = [:]
    private var rows = ["input_frame,time_s,change,mean_luma_change,new,game_at_30,generated,note"]

    init(interpolator: FrameInterpolator, writer: OutputWriter, everyFrameIsNew: Bool) {
        self.interpolator = interpolator
        self.writer = writer
        self.everyFrameIsNew = everyFrameIsNew
        reserve.isEnabled = false // AppController.isReserveEnabled starts off.
    }

    /// Handles a frame that arrived at a 60 Hz slot. Frames before the segment (negative `index`) only warm the
    /// classifier and the queue up; nothing about them is recorded.
    func arrive(_ frame: CVPixelBuffer, index: Int, slot: Int, time: Double) {
        let isRecorded = index >= 0
        // Capture.captureOutput: change against the previous frame, then the cadence.
        let sample = LumaSample(frame)
        let hadPrevious = lastSample != nil
        let difference = lastSample.map { sample.difference(from: $0) } ?? (strength: 0.0, meanLumaChange: 255.0)
        lastSample = sample
        let luma = sample.averageLuma
        let reading: Cadence.Reading
        if everyFrameIsNew {
            // Every frame of a 30 fps file is a game frame; the number of generated frames follows the spacing,
            // as Cadence decides it for the card.
            let interval = lastNewSlot.map { slot - $0 } ?? 2
            reading = Cadence.Reading(isGameAt30: true, isNewFrame: true,
                                      generatedFrameCount: Cadence.generatedFrameCount(interval: interval, hadExactRepeat: false))
        } else {
            reading = cadence.read(difference.strength)
        }

        var generatedCount = 0, note = ""
        if isRecorded, reading.isNewFrame || writer.sourceCount == 0 { currentSource = writer.addSource(frame, slot: slot) }
        if !reading.isGameAt30 {
            // Without the alternation the image passes straight through.
            note = "passthrough"
            dispatch(frame, luma: luma, generatedCount: 0, index: index, motion: difference.strength, isRecorded: isRecorded, note: &note)
        } else if !reading.isNewFrame {
            note = "duplicate"
        } else {
            let isTooFast = difference.strength > AppReplay.motionLimit * AppReplay.motionLimit
            let isSceneCut = difference.meanLumaChange >= AppReplay.sceneCutLumaChange
            generatedCount = !isSceneCut && !isTooFast ? reading.generatedFrameCount : 0
            if !hadPrevious { note = "no previous frame" }
            else if isSceneCut { note = "scene cut" }
            else if isTooFast { note = "too fast" }
            else if generatedCount == 0 { note = "stall" }
            generatedCount = dispatch(frame, luma: luma, generatedCount: generatedCount, index: index,
                                      motion: difference.strength, isRecorded: isRecorded, note: &note)
        }
        if reading.isNewFrame { lastNewSlot = slot }

        guard isRecorded else { return }
        counts["input", default: 0] += 1
        if reading.isNewFrame { counts["new", default: 0] += 1 }
        if !note.isEmpty { counts[note, default: 0] += 1 }
        rows.append([String(index), String(format: "%.4f", time), String(Int(difference.strength.squareRoot())),
                     String(format: "%.1f", difference.meanLumaChange), reading.isNewFrame ? "1" : "0",
                     reading.isGameAt30 ? "1" : "0", String(generatedCount), note].joined(separator: ","))
    }

    /// FramePipeline.dispatch: generates the requested frames between the last real frame sent and this one,
    /// then queues them with the real frame. Returns how many were generated.
    @discardableResult
    private func dispatch(_ frame: CVPixelBuffer, luma: Double, generatedCount requested: Int, index: Int, motion: Double,
                          isRecorded: Bool, note: inout String) -> Int {
        var requested = requested
        // The refill asks for an extra frame only when the reserve ran short; with the reserve off it never does.
        if requested == 1, reserve.requestExtraFrame(motion: motion) { requested = 2 }
        var ready: [Image] = []
        if requested > 0, let previous = lastNewFrame {
            let darker = min(luma, lastNewFrameLuma)
            var source = previous
            for _ in 1...requested {
                let (generated, milliseconds) = timedMiddleFrame(interpolator, source, frame)
                guard let generated else {
                    note = "failed"
                    break
                }
                if darker > AppReplay.darkCheckMinimumLuma, LumaSample(generated).averageLuma < darker * AppReplay.darkFraction {
                    note = "dark generated"
                    break
                }
                // FramePipeline: the generator tints the edges green in a camera turn.
                if motion >= BorderRepair.minimumMotion * BorderRepair.minimumMotion {
                    BorderRepair.repair(generated, between: source, and: frame)
                }
                if isRecorded {
                    timings.milliseconds.append(milliseconds)
                    counts["generated", default: 0] += 1
                }
                ready.append(Image(frame: generated, kind: .generated, inputFrame: index, source: currentSource, generationMS: milliseconds))
                source = generated
            }
        }
        lastNewFrame = frame
        lastNewFrameLuma = luma
        queue += ready + [Image(frame: frame, kind: .real, inputFrame: index, source: currentSource)]
        if queue.count > AppReplay.queueLimit { queue.removeFirst(queue.count - AppReplay.queueLimit) }
        return ready.count
    }

    /// DisplayLoop.drawTick: shows the next image in the queue, or the previous image again when it is empty.
    func pull(isRecorded: Bool) {
        var shown = queue.isEmpty ? nil : queue.removeFirst()
        let trimmed = min(reserve.recordPull(remaining: queue.count), queue.count)
        queue.removeFirst(trimmed)
        if isRecorded { counts["trimmed", default: 0] += trimmed }
        if shown == nil, let last = lastShown {
            shown = Image(frame: last.frame, kind: .repeated, inputFrame: last.inputFrame, source: last.source)
        }
        guard let shown else { return }
        if shown.kind != .repeated { lastShown = shown }
        if isRecorded {
            writer.addOutput(shown.frame, kind: shown.kind, inputFrame: shown.inputFrame, source: shown.source, generationMS: shown.generationMS)
        }
    }

    /// Images still queued when the input ends, shown on the refreshes that follow.
    func flush() {
        while !queue.isEmpty { pull(isRecorded: true) }
    }

    func writeInputCSV() throws {
        try (rows.joined(separator: "\n") + "\n").write(toFile: "\(writer.directory)/input.csv", atomically: true, encoding: .utf8)
    }
}

/// Seconds of input read before the segment, so the cadence has measured the noise floor when it starts
/// (Cadence.noiseFloorWindow frames at 60 fps).
let prerollSeconds = Double(Cadence.noiseFloorWindow) / 60

func runReplay(_ options: Options, _ path: String, _ interpolator: FrameInterpolator, _ writer: OutputWriter) async throws {
    let readStart = max(0, options.start - prerollSeconds)
    let reader = try await ClipReader(path: path, start: readStart,
                                      length: options.duration.map { $0 + options.start - readStart })
    let everyFrameIsNew = reader.frameRate <= 35
    print(String(format: "Input: %@, %dx%d, %.2f fps nominal, %.2f s. Segment from %.2f s%@.", path,
                 Int(reader.size.width), Int(reader.size.height), reader.frameRate, reader.duration, options.start,
                 options.duration.map { String(format: " for %.2f s", $0) } ?? " to the end"))
    print(everyFrameIsNew
          ? "At 35 fps or less: every frame is a game frame, and each one stays two 60 Hz refreshes."
          : "Above 35 fps: treated as a capture card recording; the app's cadence classifies each frame.")
    if Int(reader.size.width) != width || Int(reader.size.height) != height {
        print("Frames are scaled to \(width)x\(height) (aspect fit) before interpolation.")
    }

    let replay = AppReplay(interpolator: interpolator, writer: writer, everyFrameIsNew: everyFrameIsNew)
    let framePeriodSlots = everyFrameIsNew ? 2 : 1
    var index = 0, nextSlot: Int?, lastSlot = 0
    while let (frame, time) = try reader.next() {
        let isRecorded = time >= options.start - 0.25 / 60
        // The refresh this frame lands on, counted from the start of the segment.
        var slot = Int(((time - options.start) * 60).rounded())
        if let next = nextSlot {
            slot = max(slot, next)
            // Refreshes without a new frame from the input: the display pulls anyway.
            for empty in next..<slot { replay.pull(isRecorded: empty >= 0) }
        }
        replay.arrive(frame, index: isRecorded ? index : -1, slot: slot, time: time)
        replay.pull(isRecorded: isRecorded)
        if isRecorded { index += 1 }
        nextSlot = slot + 1
        lastSlot = slot
    }
    guard index > 0 else { throw ReplayError("No frames in the selected segment.") }
    // The last frame stays on the input for its whole period.
    let endSlot = lastSlot + framePeriodSlots
    if let next = nextSlot { for _ in next..<max(next, endSlot) { replay.pull(isRecorded: true) } }
    replay.flush()

    let counts = replay.counts, timings = replay.timings
    func count(_ key: String) -> Int { counts[key] ?? 0 }
    let input = count("input")
    print(String(format: "Input frames: %d. New: %d (%.1f%%), duplicates dropped: %d, passed through without generation (no 30 fps alternation): %d.",
                 input, count("new"), 100 * Double(count("new")) / Double(max(1, input)), count("duplicate"), count("passthrough")))
    let skips = ["too fast", "scene cut", "stall", "dark generated", "failed", "no previous frame"]
    print("Generated: \(count("generated")). New frames without a generated frame: "
          + skips.map { "\($0) \(count($0))" }.joined(separator: ", ") + ".")
    let shown = writer.outputCounts
    print("Output: \(writer.outputCount) images at 60 Hz: \(shown[.real] ?? 0) real, \(shown[.generated] ?? 0) generated, "
          + "\(shown[.repeated] ?? 0) repeated (display queue empty), \(count("trimmed")) trimmed by the reserve controller.")
    timings.report()

    var stats: [String: Any] = [
        "mode": everyFrameIsNew ? "clip30" : "clip60", "input": path, "input_fps": reader.frameRate,
        "input_width": Int(reader.size.width), "input_height": Int(reader.size.height), "start_s": options.start,
        "source_frames": writer.sourceCount, "output_frames": writer.outputCount, "mean_ms": timings.mean, "p95_ms": timings.p95,
    ]
    for (key, value) in counts { stats[key.replacingOccurrences(of: " ", with: "_")] = value }
    try writer.finish(endSlot: endSlot, stats: stats)
    try replay.writeInputCSV()
}
