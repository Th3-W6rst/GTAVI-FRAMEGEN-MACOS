// interpolation-demo: doubles 30 fps video to 60 fps with VideoToolbox's low-latency frame interpolation,
// through the app's own code: Sources/FrameInterpolator.swift (1080p, 420v, phase 0.5, 50 ms timeout),
// Sources/Cadence.swift, Sources/FrameAnalysis.swift and Sources/Reserve.swift are compiled in by run.sh.
//
// Two sources:
// - Synthetic (default): renders a procedural 30 fps scene. The true middle frame is known, so the tool reports
//   how close the generated frame gets to it (luma PSNR), next to repeating the previous frame and blending.
// - A video file (--input): a capture card recording at 60 fps (from Tools/record-clip.sh), classified frame by
//   frame with the app's cadence, or a 30 fps file, where every frame is a game frame. See Replay.swift.
//
// Writes, under the output directory: source30/ (the real game frames), output60/ (one image per 60 Hz
// refresh), source30.ffconcat, frames.csv, stats.json, and in clip mode input.csv (one row per input frame).
//
// Build and run with run.sh. Requires macOS 26 or later on Apple Silicon.

import Foundation
import VideoToolbox

struct Options {
    var outputDirectory = "interpolation-demo-output"
    var frameCount = 90
    var speed = 1.0
    var writePNGs = true
    var input: String?
    var start = 0.0
    var duration: Double?

    init(_ arguments: [String]) {
        var iterator = arguments.dropFirst().makeIterator()
        func number(_ name: String) -> Double {
            guard let value = iterator.next().flatMap(Double.init), value >= 0 else {
                fputs("\(name) needs a number of seconds (0 or more).\n", stderr)
                exit(2)
            }
            return value
        }
        while let argument = iterator.next() {
            switch argument {
            case "--out": outputDirectory = iterator.next() ?? outputDirectory
            case "--frames": frameCount = max(2, Int(iterator.next() ?? "") ?? frameCount)
            case "--speed": speed = Double(iterator.next() ?? "") ?? speed
            case "--no-png": writePNGs = false
            case "--input": input = iterator.next()
            case "--start": start = number(argument)
            case "--duration": duration = number(argument)
            case "--motion-limit": AppReplay.motionLimit = number(argument)
            case "-h", "--help":
                print("""
                Usage: interpolation-demo [--out DIR] [--no-png] [--frames N] [--speed X]
                       interpolation-demo --input FILE [--start S] [--duration S] [--motion-limit N] [--out DIR] [--no-png]
                  --out DIR       Output directory (default: \(outputDirectory))
                  --no-png        Only measure; do not write PNG files
                Synthetic scene (default):
                  --frames N      Number of 30 fps source frames to render (default: \(frameCount))
                  --speed X       Camera speed multiplier; 1.0 pans the nearest layer 30 px per source frame
                Video file:
                  --input FILE    A capture card recording at 60 fps, or a 30 fps video; any size, scaled to 1920x1080
                  --start S       Start of the segment, in seconds (default: 0)
                  --duration S    Length of the segment, in seconds (default: to the end)
                  --motion-limit N  No generation above this motion, as in the app (default: 12000)
                """)
                exit(0)
            default:
                fputs("Unknown argument: \(argument). Use --help.\n", stderr)
                exit(2)
            }
        }
        if input == nil, start > 0 || duration != nil {
            fputs("--start and --duration only apply with --input.\n", stderr)
            exit(2)
        }
    }
}

let options = Options(CommandLine.arguments)
guard let interpolator = FrameInterpolator(width: width, height: height),
      let configuration = VTLowLatencyFrameInterpolationConfiguration(frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1)
else {
    fputs("VTLowLatencyFrameInterpolation is not supported here (needs macOS 26+ on Apple Silicon).\n", stderr)
    exit(1)
}
print("VTLowLatencyFrameInterpolation: \(width)x\(height), supported pixel formats: \(configuration.supportedPixelFormats.map(fourCC).joined(separator: ", "))")

do {
    let writer = try OutputWriter(directory: options.outputDirectory, writesPNGs: options.writePNGs)
    if let input = options.input {
        try await runReplay(options, input, interpolator, writer)
    } else {
        try runSynthetic(options, interpolator, writer)
    }
    if options.writePNGs { print("Wrote \(writer.source30)/ and \(writer.output60)/") }
} catch {
    fputs("Error: \(error)\n", stderr)
    exit(1)
}
