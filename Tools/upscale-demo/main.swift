// upscale-demo: shows what MetalFX does to a 1080p frame on a 4K display, through the app's own drawing path.
//
// For each 1920x1080 PNG it writes two 3840x2160 images, both drawn the way Sources/Renderer.swift draws a frame:
// - NAME-metalfx.png: upscaling on (key R, the default). The frame is converted to RGB at its own size, upscaled by
//   MTLFXSpatialScaler (the descriptor of Renderer.prepareScaler: bgra8Unorm in and out, perceptual colour
//   processing) and copied to the display texture pixel for pixel.
// - NAME-stretched.png: upscaling off. The conversion pass draws straight into the 3840x2160 display texture, so
//   the stretch is the conversion shader's own bilinear sampling of the luma and chroma planes.
// The shaders are not copied: they are read from the shaderSource literal in Sources/Renderer.swift (--renderer)
// and compiled at run time, exactly as the app does. Only the pipeline, texture and scaler setup is mirrored here,
// because Renderer keeps it private and needs a real CAMetalDrawable.
//
// The PNG is turned into the same kind of frame the capture card delivers: a 420v pixel buffer (8-bit, BT.709,
// limited range, 4:2:0, chroma averaged over 2x2 pixels), from the PNG's stored values without colour management.
//
// It then measures, on the GPU (command buffer GPUStartTime to GPUEndTime, one command buffer at a time, after a
// warm-up), the MetalFX encode alone and each whole drawing path, and writes timing.json next to the images, with
// the CPU load average and how busy the GPU was before the run (other apps' GPU work stretches these times).
//
// Build and run with run.sh. Requires macOS 26 or later on Apple Silicon.

import CoreVideo
import Foundation
import ImageIO
import IOKit
import Metal
import MetalFX
import UniformTypeIdentifiers

struct Options {
    var renderer = "Sources/Renderer.swift"
    var outputDirectory = "upscale-demo-output"
    var outputSize: (width: Int, height: Int)?
    var iterations = 120
    var warmUp = 30
    var inputs: [String] = []

    init(_ arguments: [String]) {
        var iterator = arguments.dropFirst().makeIterator()
        func count(_ name: String) -> Int {
            guard let value = iterator.next().flatMap(Int.init), value > 0 else { fail("\(name) needs a positive number.", 2) }
            return value
        }
        while let argument = iterator.next() {
            switch argument {
            case "--renderer": renderer = iterator.next() ?? renderer
            case "--out": outputDirectory = iterator.next() ?? outputDirectory
            case "--size":
                let parts = (iterator.next() ?? "").split(separator: "x").compactMap { Int($0) }
                guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { fail("--size needs WIDTHxHEIGHT, e.g. 3840x2160.", 2) }
                outputSize = (parts[0], parts[1])
            case "--iterations": iterations = count(argument)
            case "--warm-up": warmUp = count(argument)
            case "-h", "--help":
                print("""
                Usage: upscale-demo [--renderer FILE] [--out DIR] [--size WxH] [--iterations N] [--warm-up N] IMAGE.png...
                  --renderer FILE  The app's Sources/Renderer.swift, whose shaders are compiled (default: \(renderer))
                  --out DIR        Output directory (default: \(outputDirectory))
                  --size WxH       Display size (default: twice the image, 3840x2160 for 1920x1080)
                  --iterations N   Timed frames per measurement, after the warm-up (default: \(iterations))
                  --warm-up N      Untimed frames before each measurement (default: \(warmUp))
                """)
                exit(0)
            default:
                if argument.hasPrefix("-") { fail("Unknown argument: \(argument). Use --help.", 2) }
                inputs.append(argument)
            }
        }
        if inputs.isEmpty { fail("Give at least one PNG. Use --help.", 2) }
    }
}

func fail(_ message: String, _ status: Int32 = 1) -> Never {
    fputs(message + "\n", stderr)
    exit(status)
}

/// The body of `shaderSource` in Renderer.swift, with the literal's indentation removed as Swift does.
func appShaderSource(from path: String) -> String {
    guard let file = try? String(contentsOfFile: path, encoding: .utf8) else { fail("Cannot read \(path).") }
    let lines = file.components(separatedBy: "\n")
    guard let start = lines.firstIndex(where: { $0.contains("shaderSource = \"\"\"") }),
          let end = lines[(start + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "\"\"\"" })
    else { fail("No shaderSource = \"\"\" ... \"\"\" literal in \(path).") }
    let indentation = lines[end].prefix(while: { $0 == " " }).count
    let body = lines[(start + 1)..<end].map { String($0.dropFirst(min(indentation, $0.prefix(while: { $0 == " " }).count))) }
    let source = body.joined(separator: "\n")
    // Escapes and interpolation would mean something different in a Swift literal; the shader uses neither.
    if source.contains("\\") { fail("The shader literal in \(path) contains a backslash; extend appShaderSource to unescape it.") }
    return source
}

struct RGBImage {
    let width: Int, height: Int
    let pixels: [UInt8]  // RGBX, as stored in the file

    init(path: String) {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { fail("Cannot read \(path) as an image.") }
        width = image.width
        height = image.height
        if width % 2 != 0 || height % 2 != 0 { fail("\(path) is \(width)x\(height); 420v needs even sizes.") }
        let (w, h) = (width, height)
        // The values are taken as stored, with no colour management, the way the app takes the capture card's
        // signal: drawing into the image's own RGB colour space converts nothing. (ffmpeg tags its PNGs with the
        // BT.709 transfer; converting that to sRGB would darken the frame by about 6 levels.)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        self.pixels = pixels
    }

    /// The frame as the capture card hands it to the app: 420v (BT.709, limited range), IOSurface-backed for Metal.
    func pixelBuffer() -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { fail("Cannot create a \(width)x\(height) 420v pixel buffer.") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        func clamp(_ value: Double) -> UInt8 { UInt8(max(0, min(255, value.rounded()))) }
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                var cb = 0.0, cr = 0.0
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                    let i = ((y + dy) * width + x + dx) * 4
                    let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
                    let yValue = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    luma[(y + dy) * lumaStride + x + dx] = clamp(16 + 219 * yValue)
                    cb += (b - yValue) / 1.8556
                    cr += (r - yValue) / 1.5748
                }
                chroma[(y / 2) * chromaStride + x] = clamp(128 + 224 * cb / 4)
                chroma[(y / 2) * chromaStride + x + 1] = clamp(128 + 224 * cr / 4)
            }
        }
        return buffer
    }
}

func writePNG(_ texture: MTLTexture, to path: String) {
    let width = texture.width, height = texture.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    // bgra8Unorm in memory; the app tags its layer sRGB, so the PNG is sRGB too.
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                              decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fail("Cannot write \(path).") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("Cannot write \(path).") }
}

struct Timing: Codable {
    let mean_ms: Double, p95_ms: Double, min_ms: Double, max_ms: Double

    init(_ samples: [Double]) {
        let sorted = samples.sorted()
        mean_ms = samples.reduce(0, +) / Double(samples.count)
        p95_ms = sorted[min(sorted.count - 1, Int((0.95 * Double(sorted.count - 1)).rounded()))]
        min_ms = sorted[0]
        max_ms = sorted[sorted.count - 1]
    }

    var text: String { String(format: "mean %.2f ms, p95 %.2f ms (min %.2f, max %.2f)", mean_ms, p95_ms, min_ms, max_ms) }
}

/// The app's drawing path for one frame size, with the textures and scaler Renderer would create for it.
final class DrawingPath {
    let device: MTLDevice, queue: MTLCommandQueue
    let conversionPipeline: MTLRenderPipelineState, copyPipeline: MTLRenderPipelineState
    let scaler: MTLFXSpatialScaler
    let scalerInput: MTLTexture, scalerOutput: MTLTexture
    /// Stands in for the CAMetalDrawable's texture (bgra8Unorm, the display size), readable so it can be saved.
    let display: MTLTexture
    let luma: MTLTexture, chroma: MTLTexture
    private let planes: [CVMetalTexture]

    init(device: MTLDevice, shaderSource: String, frame: CVPixelBuffer, outputWidth: Int, outputHeight: Int) {
        self.device = device
        queue = device.makeCommandQueue()!
        // Renderer.init: the same library, functions and pixel format.
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: shaderSource, options: nil) } catch { fail("The app's shaders do not compile: \(error)") }
        func pipeline(_ fragment: String) -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            guard let vertexFunction = library.makeFunction(name: "fullScreenVertex"),
                  let fragmentFunction = library.makeFunction(name: fragment)
            else { fail("Renderer.swift no longer has fullScreenVertex or \(fragment); update upscale-demo.") }
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try! device.makeRenderPipelineState(descriptor: descriptor)
        }
        conversionPipeline = pipeline("convertYCbCr")
        copyPipeline = pipeline("copyImage")

        // Renderer.texture(of:plane:format:): the planes through a CVMetalTextureCache.
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        func plane(_ index: Int, _ format: MTLPixelFormat) -> CVMetalTexture {
            var texture: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache!, frame, nil, format, CVPixelBufferGetWidthOfPlane(frame, index),
                                                      CVPixelBufferGetHeightOfPlane(frame, index), index, &texture)
            return texture!
        }
        planes = [plane(0, .r8Unorm), plane(1, .rg8Unorm)]
        luma = CVMetalTextureGetTexture(planes[0])!
        chroma = CVMetalTextureGetTexture(planes[1])!

        // Renderer.prepareScaler: the same descriptor and texture setup.
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = width
        descriptor.inputHeight = height
        descriptor.outputWidth = outputWidth
        descriptor.outputHeight = outputHeight
        descriptor.colorTextureFormat = .bgra8Unorm
        descriptor.outputTextureFormat = .bgra8Unorm
        descriptor.colorProcessingMode = .perceptual
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device), let scaler = descriptor.makeSpatialScaler(device: device)
        else { fail("MTLFXSpatialScaler is not supported on \(device.name).") }
        self.scaler = scaler
        let small = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        small.usage = scaler.colorTextureUsage.union([.renderTarget, .shaderRead])
        small.storageMode = .private
        let large = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: outputWidth, height: outputHeight, mipmapped: false)
        large.usage = scaler.outputTextureUsage.union(.shaderRead)
        large.storageMode = .private
        scalerInput = device.makeTexture(descriptor: small)!
        scalerOutput = device.makeTexture(descriptor: large)!
        let screen = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: outputWidth, height: outputHeight, mipmapped: false)
        screen.usage = [.renderTarget, .shaderRead]
        screen.storageMode = .shared
        display = device.makeTexture(descriptor: screen)!
    }

    private func fullScreenPass(_ commandBuffer: MTLCommandBuffer, to target: MTLTexture, _ pipeline: MTLRenderPipelineState,
                                _ textures: [MTLTexture], shadowExponent: Float? = nil) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
        if var exponent = shadowExponent { encoder.setFragmentBytes(&exponent, length: MemoryLayout<Float>.size, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    // Renderer.draw with the default shadowExponent of 1 (the image as it came).
    func encodeConversion(_ commandBuffer: MTLCommandBuffer, to target: MTLTexture) {
        fullScreenPass(commandBuffer, to: target, conversionPipeline, [luma, chroma], shadowExponent: 1)
    }

    func encodeMetalFX(_ commandBuffer: MTLCommandBuffer) {
        scaler.colorTexture = scalerInput
        scaler.outputTexture = scalerOutput
        scaler.encode(commandBuffer: commandBuffer)
    }

    /// Upscaling on: convert at the frame's size, MetalFX, copy to the display texture.
    func encodeUpscaled(_ commandBuffer: MTLCommandBuffer) {
        encodeConversion(commandBuffer, to: scalerInput)
        encodeMetalFX(commandBuffer)
        fullScreenPass(commandBuffer, to: display, copyPipeline, [scalerOutput])
    }

    /// Upscaling off: the conversion pass stretches the frame straight onto the display texture.
    func encodeStretched(_ commandBuffer: MTLCommandBuffer) {
        encodeConversion(commandBuffer, to: display)
    }

    func run(_ encode: (MTLCommandBuffer) -> Void) -> Double {
        let commandBuffer = queue.makeCommandBuffer()!
        encode(commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { fail("GPU error: \(error)") }
        return (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000
    }

    func measure(iterations: Int, warmUp: Int, _ encode: (MTLCommandBuffer) -> Void) -> Timing {
        for _ in 0..<warmUp { _ = run(encode) }
        return Timing((0..<iterations).map { _ in run(encode) })
    }
}

/// How busy the GPU was, in percent, from the IOAccelerator's own statistics: other apps' work shares the GPU and
/// stretches the times measured here, so the report records it.
func gpuUtilization() -> Int? {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iterator) }
    var result: Int?
    while case let service = IOIteratorNext(iterator), service != 0 {
        defer { IOObjectRelease(service) }
        let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, nil, 0)?.takeRetainedValue()
        if let value = (statistics as? [String: Any])?["Device Utilization %"] as? Int { result = max(result ?? 0, value) }
    }
    return result
}

struct Report: Codable {
    struct Frame: Codable {
        // Sizes are per frame: inputs of different sizes each get their own.
        let input: String, input_size: String, output_size: String, metalfx_png: String, stretched_png: String
        let metalfx_encode: Timing, upscaled_path: Timing, stretched_path: Timing
    }
    let device: String, color_processing_mode: String
    let iterations: Int, warm_up: Int
    let load_average_1_5_15: [Double], cpu_cores: Int
    /// GPU utilization just before the measurements, when nothing of this tool was running yet.
    let gpu_busy_before_percent: Int?
    let frames: [Frame]
}

let options = Options(CommandLine.arguments)
let gpuBusyBefore = gpuUtilization()
guard let device = MTLCreateSystemDefaultDevice() else { fail("No Metal device.") }
let shaderSource = appShaderSource(from: options.renderer)
try? FileManager.default.createDirectory(atPath: options.outputDirectory, withIntermediateDirectories: true)
var frames: [Report.Frame] = []

for input in options.inputs {
    let image = RGBImage(path: input)
    let output = options.outputSize ?? (image.width * 2, image.height * 2)
    // Renderer.draw only upscales when the display is larger than the frame in both directions.
    guard output.width > image.width, output.height > image.height else {
        fail("\(output.width)x\(output.height) is not larger than \(image.width)x\(image.height): the app would not use MetalFX.")
    }
    let sizes = ("\(image.width)x\(image.height)", "\(output.width)x\(output.height)")
    let path = DrawingPath(device: device, shaderSource: shaderSource, frame: image.pixelBuffer(),
                           outputWidth: output.width, outputHeight: output.height)
    let stem = URL(fileURLWithPath: input).deletingPathExtension().lastPathComponent
    let metalfxPNG = "\(stem)-metalfx.png", stretchedPNG = "\(stem)-stretched.png"
    _ = path.run(path.encodeUpscaled)
    writePNG(path.display, to: "\(options.outputDirectory)/\(metalfxPNG)")
    _ = path.run(path.encodeStretched)
    writePNG(path.display, to: "\(options.outputDirectory)/\(stretchedPNG)")

    // scalerInput still holds the converted frame from the upscaled run, so MetalFX alone works on the real image.
    let metalfx = path.measure(iterations: options.iterations, warmUp: options.warmUp, path.encodeMetalFX)
    let upscaled = path.measure(iterations: options.iterations, warmUp: options.warmUp, path.encodeUpscaled)
    let stretched = path.measure(iterations: options.iterations, warmUp: options.warmUp, path.encodeStretched)
    print("\(input): \(sizes.0) -> \(sizes.1) on \(device.name)")
    print("  MetalFX spatial scaler alone:              \(metalfx.text)")
    print("  Upscaling on  (convert + MetalFX + copy):  \(upscaled.text)")
    print("  Upscaling off (convert, stretched):        \(stretched.text)")
    print("  Wrote \(metalfxPNG) and \(stretchedPNG)")
    frames.append(.init(input: input, input_size: sizes.0, output_size: sizes.1, metalfx_png: metalfxPNG, stretched_png: stretchedPNG,
                        metalfx_encode: metalfx, upscaled_path: upscaled, stretched_path: stretched))
}

var load = [Double](repeating: 0, count: 3)
getloadavg(&load, 3)
print(String(format: "Load average while measuring: %.2f %.2f %.2f (%d CPU cores). GPU busy before the run: %@", load[0], load[1],
             load[2], ProcessInfo.processInfo.activeProcessorCount, gpuBusyBefore.map { "\($0)%" } ?? "unknown"))
let report = Report(device: device.name, color_processing_mode: "perceptual",
                    iterations: options.iterations, warm_up: options.warmUp,
                    load_average_1_5_15: load.map { ($0 * 100).rounded() / 100 },
                    cpu_cores: ProcessInfo.processInfo.activeProcessorCount, gpu_busy_before_percent: gpuBusyBefore, frames: frames)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
try! encoder.encode(report).write(to: URL(fileURLWithPath: "\(options.outputDirectory)/timing.json"))
print("Wrote \(options.outputDirectory)/timing.json")
