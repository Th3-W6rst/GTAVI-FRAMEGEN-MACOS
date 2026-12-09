// Synthetic mode: renders the test scene at 30 fps and doubles it to 60 fps. The true middle frame is known,
// so the generated frame is scored against it (luma PSNR), next to repeating the previous frame and blending.

import CoreVideo
import Foundation

func runSynthetic(_ options: Options, _ interpolator: FrameInterpolator, _ writer: OutputWriter) throws {
    let sourceFPS = 30.0
    let scene = Scene(speed: options.speed)
    let toYUV = makeTransferSession()

    /// Renders the scene at a time and converts it to 420v, like the capture path does.
    func capture(_ time: Double) -> CVPixelBuffer {
        let rgb = makeBuffer(rgbPool)
        tagBT709(rgb)
        render(scene, time: time, into: rgb)
        let yuv = makeBuffer(yuvPool)
        transfer(toYUV, rgb, yuv)
        tagBT709(yuv)
        return yuv
    }

    var timings = Timings()
    var failures = 0
    var scores: [(generated: Double, repeated: Double, blended: Double)] = []
    var previous = capture(0)
    writer.addSource(previous, slot: 0)
    writer.addOutput(previous, kind: .real, inputFrame: 0, source: 0)
    for index in 1..<options.frameCount {
        let current = capture(Double(index) / sourceFPS)
        writer.addSource(current, slot: index * 2)
        let (generated, milliseconds) = timedMiddleFrame(interpolator, previous, current)
        if let generated {
            timings.milliseconds.append(milliseconds)
            writer.addOutput(generated, kind: .generated, inputFrame: index, source: index, generationMS: milliseconds)
            let truth = luma(capture((Double(index) - 0.5) / sourceFPS))
            let before = luma(previous), after = luma(current)
            scores.append((psnr(luma(generated), truth), psnr(before, truth), psnr(average(before, after), truth)))
        } else {
            // The app would show the previous image again for this refresh.
            failures += 1
            writer.addOutput(previous, kind: .repeated, inputFrame: index - 1, source: index - 1)
        }
        writer.addOutput(current, kind: .real, inputFrame: index, source: index)
        previous = current
    }

    print("Generated \(timings.milliseconds.count) middle frames from \(options.frameCount) source frames (\(failures) failed).")
    timings.report()
    var stats: [String: Any] = [
        "mode": "synthetic", "source_frames": options.frameCount, "generated": timings.milliseconds.count,
        "failed": failures, "mean_ms": timings.mean, "p95_ms": timings.p95,
    ]
    if !scores.isEmpty {
        let n = Double(scores.count)
        let generated = scores.map(\.generated).reduce(0, +) / n, repeated = scores.map(\.repeated).reduce(0, +) / n
        let blended = scores.map(\.blended).reduce(0, +) / n
        print(String(format: "Luma PSNR against the true middle frame: generated %.2f dB, repeat previous %.2f dB, 50/50 blend %.2f dB",
                     generated, repeated, blended))
        stats["psnr_generated_db"] = generated
        stats["psnr_repeat_db"] = repeated
        stats["psnr_blend_db"] = blended
    }
    try writer.finish(endSlot: options.frameCount * 2, stats: stats)
}
