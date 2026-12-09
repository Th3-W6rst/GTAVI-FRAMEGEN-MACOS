// Pixel buffers, colour conversion and the output writer shared by the synthetic and the clip modes.

import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Every frame handed to the interpolator is 1920x1080, the largest size it accepts on an M4 and what the app
/// receives from the capture card.
let width = 1920
let height = 1080
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func makePool(_ attributes: [String: Any]) -> CVPixelBufferPool {
    var pool: CVPixelBufferPool?
    CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    guard let pool else { fatalError("Could not create a pixel buffer pool with \(attributes)") }
    return pool
}

func makeBuffer(_ pool: CVPixelBufferPool) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
    guard let buffer else { fatalError("Pixel buffer pool is exhausted") }
    return buffer
}

let ioSurface: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
let rgbPool = makePool(ioSurface.merging([
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
]) { $1 })
/// The app receives "420v" (8-bit 4:2:0, video range, IOSurface-backed) from AVCaptureVideoDataOutput; both
/// modes feed the interpolator the same.
let yuvPool = makePool(ioSurface.merging([
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
]) { $1 })

/// Tags a buffer as HD video (BT.709), which is what a 1080p capture card delivers.
func tagBT709(_ buffer: CVPixelBuffer) {
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
}

/// A pixel transfer session that converts to BT.709 and, when the sizes differ, scales to fit the destination
/// with black bars (aspect fit).
func makeTransferSession() -> VTPixelTransferSession {
    var session: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
    guard let session else { fatalError("Could not create a pixel transfer session") }
    VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
    VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
    VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
    VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox)
    return session
}

func transfer(_ session: VTPixelTransferSession, _ source: CVPixelBuffer, _ destination: CVPixelBuffer) {
    let status = VTPixelTransferSessionTransferImage(session, from: source, to: destination)
    guard status == noErr else { fatalError("Pixel transfer failed: \(status)") }
}

/// Copies a BGRA buffer into a CGImage, so the buffer can go back to its pool while the PNG is encoded.
func makeImage(_ buffer: CVPixelBuffer) -> CGImage {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    let data = Data(bytes: CVPixelBufferGetBaseAddress(buffer)!, count: bytesPerRow * height)
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                   space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                   provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

func writePNG(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let destination = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Could not create \(path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Could not write \(path)") }
}

/// Luma (Y plane) of a 4:2:0 buffer, used to compare frames.
func luma(_ buffer: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    var plane = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width { plane[y * width + x] = base[y * rowBytes + x] }
    }
    return plane
}

func psnr(_ a: [UInt8], _ b: [UInt8]) -> Double {
    var sum = 0.0
    for i in 0..<a.count {
        let d = Double(a[i]) - Double(b[i])
        sum += d * d
    }
    let mse = sum / Double(a.count)
    return mse == 0 ? 99 : 10 * log10(255 * 255 / mse)
}

func average(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
    zip(a, b).map { UInt8((Int($0) + Int($1) + 1) / 2) }
}

func fourCC(_ code: UInt32) -> String {
    String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> UInt32($0)) & 0xFF))) })
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
}

/// Interpolation time per generated frame. The first calls include warm-up (model load, buffer allocation)
/// and are reported separately.
struct Timings {
    static let warmUpCalls = 3
    var milliseconds: [Double] = []

    var steady: [Double] { Array(milliseconds.dropFirst(Timings.warmUpCalls)) }
    var mean: Double { steady.isEmpty ? 0 : steady.reduce(0, +) / Double(steady.count) }
    var p95: Double { steady.isEmpty ? 0 : percentile(steady, 0.95) }

    func report() {
        let steady = steady
        guard !steady.isEmpty else { return }
        let warmUp = milliseconds.prefix(Timings.warmUpCalls).map { String(format: "%.1f", $0) }
        print(String(format: "Interpolation time per generated frame: mean %.2f ms, median %.2f ms, p95 %.2f ms, max %.2f ms (n = %d, after %d warm-up calls: %@ ms)",
                     mean, percentile(steady, 0.5), p95, steady.max()!, steady.count, warmUp.count, warmUp.joined(separator: ", ")))
    }
}

/// Times one call to the app's interpolator, in milliseconds.
func timedMiddleFrame(_ interpolator: FrameInterpolator, _ previous: CVPixelBuffer, _ current: CVPixelBuffer) -> (CVPixelBuffer?, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let generated = interpolator.middleFrame(between: previous, and: current)
    return (generated, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
}

/// Writes the frames and the files that describe them:
///   source30/NNNN.png    the real game frames, each one once
///   source30.ffconcat    the same frames with how long each one was on the input (an ffmpeg concat list), so
///                        the input plays back in real time next to the output
///   output60/NNNN.png    one image per 60 Hz display refresh: real, generated or repeated
///   frames.csv           what each output image is
///   stats.json           counts and interpolation times, for the README asset scripts
final class OutputWriter {
    enum Kind: String { case real, generated, repeated = "repeat" }

    let directory: String
    let writesPNGs: Bool
    private(set) var sourceCount = 0
    private(set) var outputCounts: [Kind: Int] = [:]
    private var sourceStartSlots: [Int] = []
    private var rows = ["output,kind,input_frame,source30,generation_ms"]
    private let toRGB = makeTransferSession()
    private let queue = DispatchQueue(label: "png", attributes: .concurrent)
    private let group = DispatchGroup()
    private let limit = DispatchSemaphore(value: 8)

    var source30: String { "\(directory)/source30" }
    var output60: String { "\(directory)/output60" }
    var outputCount: Int { outputCounts.values.reduce(0, +) }

    init(directory: String, writesPNGs: Bool) throws {
        self.directory = directory
        self.writesPNGs = writesPNGs
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for name in ["source30", "output60", "source30.ffconcat", "frames.csv", "stats.json", "input.csv", "side-by-side.mp4"] {
            try? FileManager.default.removeItem(atPath: "\(directory)/\(name)")
        }
        if writesPNGs {
            for path in [source30, output60] { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        }
    }

    /// Adds a real game frame that appeared on the input at the given 60 Hz slot. Returns its source30 number.
    @discardableResult
    func addSource(_ frame: CVPixelBuffer, slot: Int) -> Int {
        save(frame, "\(source30)/\(name(sourceCount))")
        sourceStartSlots.append(slot)
        sourceCount += 1
        return sourceCount - 1
    }

    /// Adds the image shown on the next display refresh.
    func addOutput(_ frame: CVPixelBuffer, kind: Kind, inputFrame: Int?, source: Int?, generationMS: Double? = nil) {
        rows.append([String(outputCount), kind.rawValue, inputFrame.map(String.init) ?? "", source.map(String.init) ?? "",
                     generationMS.map { String(format: "%.2f", $0) } ?? ""].joined(separator: ","))
        save(frame, "\(output60)/\(name(outputCount))")
        outputCounts[kind, default: 0] += 1
    }

    /// Waits for the PNGs and writes the lists. `endSlot` is the 60 Hz slot where the input ended.
    func finish(endSlot: Int, stats: [String: Any]) throws {
        group.wait()
        try (rows.joined(separator: "\n") + "\n").write(toFile: "\(directory)/frames.csv", atomically: true, encoding: .utf8)
        // Each image opens at 60 frames per second, so the list's times land on whole refreshes; with the image
        // demuxer's default of 25 they would be rounded to 1/25 s.
        var concat = ["ffconcat version 1.0"]
        for (index, start) in sourceStartSlots.enumerated() {
            let end = index + 1 < sourceStartSlots.count ? sourceStartSlots[index + 1] : max(endSlot, start + 1)
            concat += ["file 'source30/\(name(index))'", "option framerate 60", String(format: "duration %.6f", Double(end - start) / 60)]
        }
        // The concat demuxer ignores the last entry's duration unless the file is listed once more.
        if sourceCount > 0 { concat += ["file 'source30/\(name(sourceCount - 1))'", "option framerate 60"] }
        try (concat.joined(separator: "\n") + "\n").write(toFile: "\(directory)/source30.ffconcat", atomically: true, encoding: .utf8)
        let data = try JSONSerialization.data(withJSONObject: stats, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: "\(directory)/stats.json"))
    }

    private func name(_ index: Int) -> String { String(format: "%04d.png", index) }

    /// Converts a 420v frame to RGB and writes it as PNG in the background.
    private func save(_ yuv: CVPixelBuffer, _ path: String) {
        guard writesPNGs else { return }
        let rgb = makeBuffer(rgbPool)
        transfer(toRGB, yuv, rgb)
        let image = makeImage(rgb)
        limit.wait()
        queue.async(group: group) {
            writePNG(image, to: path)
            self.limit.signal()
        }
    }
}
