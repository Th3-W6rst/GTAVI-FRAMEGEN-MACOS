// interpolation-demo: renders a synthetic 30 fps scene and doubles it to 60 fps with VideoToolbox's
// low-latency frame interpolation, configured exactly like the app does it. No capture card needed.
//
// For every pair of consecutive 30 fps frames it asks VTLowLatencyFrameInterpolation for the frame at
// phase 0.5, times the call, and writes:
//   <out>/source30/NNNN.png   the 30 fps source frames
//   <out>/output60/NNNN.png   the 60 fps result: even numbers are source frames, odd numbers are generated
// The scene is procedural, so the true middle frame is also known. The tool renders it and reports how
// close the generated frame gets to it (luma PSNR), next to the two cheap alternatives: repeating the
// previous frame and blending the two neighbours.
//
// Build and run with run.sh. Requires macOS 26 or later on Apple Silicon.

import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

let width = 1920
let height = 1080
let sourceFPS = 30.0

// MARK: - Options

struct Options {
    var outputDirectory = "interpolation-demo-output"
    var frameCount = 90
    var speed = 1.0
    var writePNGs = true

    init(_ arguments: [String]) {
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--out": outputDirectory = iterator.next() ?? outputDirectory
            case "--frames": frameCount = max(2, Int(iterator.next() ?? "") ?? frameCount)
            case "--speed": speed = Double(iterator.next() ?? "") ?? speed
            case "--no-png": writePNGs = false
            case "-h", "--help":
                print("""
                Usage: interpolation-demo [--out DIR] [--frames N] [--speed X] [--no-png]
                  --out DIR    Output directory (default: \(outputDirectory))
                  --frames N   Number of 30 fps source frames to render (default: \(frameCount))
                  --speed X    Camera speed multiplier; 1.0 pans the nearest layer 30 px per source frame
                  --no-png     Only measure; do not write PNG files
                """)
                exit(0)
            default:
                fputs("Unknown argument: \(argument). Use --help.\n", stderr)
                exit(2)
            }
        }
    }
}

// MARK: - Deterministic randomness

/// Hash-based random numbers, so building k always looks the same no matter which frame draws it.
func hash(_ values: Int...) -> UInt64 {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    for value in values {
        state ^= UInt64(bitPattern: Int64(value)) &+ 0x9E37_79B9_7F4A_7C15 &+ (state << 6) &+ (state >> 2)
        state = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
        state = (state ^ (state >> 27)) &* 0x94D0_49BB_1331_11EB
        state ^= state >> 31
    }
    return state
}

func random(_ values: Int...) -> Double {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    for value in values { state = hash(Int(truncatingIfNeeded: state), value) }
    return Double(state >> 11) / Double(UInt64(1) << 53)
}

// MARK: - Scene

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

/// A neon-sunset city seen from a car driving sideways: parallax skyline layers, a perspective grid floor,
/// a car overtaking the camera, a drone and lit signs. Time is in seconds; coordinates are CoreGraphics
/// points with the origin at the bottom left.
struct Scene {
    let speed: Double
    let horizon = CGFloat(height) * 0.40
    let streetLevel = CGFloat(height) * 0.20

    func draw(_ context: CGContext, time t: Double) {
        let pan = t * speed // Each layer multiplies this by its own speed in pixels per second.
        drawSky(context)
        drawStars(context, pan: pan * 30)
        drawSun(context)
        drawSkyline(context, layer: 0, offset: pan * 180, base: horizon, slot: 150, heights: 60...190, color: 0x2B0F4F)
        drawHaze(context)
        drawGround(context, pan: pan, time: t)
        drawSkyline(context, layer: 1, offset: pan * 420, base: horizon - 30, slot: 210, heights: 120...330, color: 0x1C0838)
        drawDrone(context, time: t)
        drawSkyline(context, layer: 2, offset: pan * 900, base: streetLevel, slot: 340, heights: 230...470, color: 0x0E0420)
        drawStreet(context, pan: pan)
        drawCar(context, time: t)
        drawHUD(context)
    }

    private func drawSky(_ c: CGContext) {
        let colors = [rgb(0x070216), rgb(0x22074A), rgb(0x6A0F6E), rgb(0xE8336F), rgb(0xFF9A4D)] as CFArray
        let gradient = CGGradient(colorsSpace: sRGB, colors: colors, locations: [0, 0.35, 0.62, 0.86, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: 0, y: horizon), options: [])
    }

    private func drawStars(_ c: CGContext, pan: Double) {
        let slot = 37.0
        let first = Int(floor(pan / slot)) - 1
        for k in first...(first + Int(Double(width) / slot) + 2) {
            for star in 0..<2 {
                let x = Double(k) * slot - pan + random(k, star, 1) * slot
                let y = Double(height) * (0.62 + 0.38 * random(k, star, 2))
                let size = 1.2 + 2.2 * random(k, star, 3)
                c.setFillColor(rgb(0xFFFFFF, 0.35 + 0.55 * random(k, star, 4)))
                c.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
            }
        }
    }

    private func drawSun(_ c: CGContext) {
        let center = CGPoint(x: CGFloat(width) * 0.62, y: horizon + 330)
        let radius: CGFloat = 230
        c.saveGState()
        c.setShadow(offset: .zero, blur: 90, color: rgb(0xFF4F8B, 0.9))
        c.setFillColor(rgb(0xFF6A88))
        c.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        c.restoreGState()

        c.saveGState()
        // Classic retro sun: horizontal gaps that grow towards the bottom.
        var bands: [CGRect] = [CGRect(x: 0, y: center.y + 30, width: CGFloat(width), height: CGFloat(height))]
        var y = center.y + 30
        var gap: CGFloat = 4
        while y > center.y - radius {
            let bar = max(6, 26 - gap * 1.6)
            bands.append(CGRect(x: 0, y: y - bar, width: CGFloat(width), height: bar))
            y -= bar + gap
            gap += 3
        }
        c.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        c.clip()
        c.clip(to: bands)
        let colors = [rgb(0xFFE66B), rgb(0xFF9F45), rgb(0xFF3D7F)] as CFArray
        let gradient = CGGradient(colorsSpace: sRGB, colors: colors, locations: [0, 0.5, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: center.y + radius), end: CGPoint(x: 0, y: center.y - radius), options: [])
        c.restoreGState()
    }

    private func drawHaze(_ c: CGContext) {
        let colors = [rgb(0xFF5C8A, 0), rgb(0xFF5C8A, 0.35), rgb(0xFF5C8A, 0)] as CFArray
        let gradient = CGGradient(colorsSpace: sRGB, colors: colors, locations: [0, 0.5, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: horizon + 90), end: CGPoint(x: 0, y: horizon - 40), options: [])
    }

    /// Buildings are laid out in fixed slots, each one drawn from a hash of its slot number, so the skyline
    /// is infinite and identical from frame to frame.
    private func drawSkyline(_ c: CGContext, layer: Int, offset: Double, base: CGFloat, slot: Double,
                             heights: ClosedRange<Double>, color: UInt32) {
        let first = Int(floor(offset / slot)) - 1
        for k in first...(first + Int(Double(width) / slot) + 2) {
            let w = slot * (layer == 2 ? 0.45 + 0.3 * random(layer, k, 1) : 0.55 + 0.4 * random(layer, k, 1))
            let x = Double(k) * slot - offset + (slot - w) * random(layer, k, 2)
            let h = heights.lowerBound + (heights.upperBound - heights.lowerBound) * random(layer, k, 3)
            let rect = CGRect(x: x, y: Double(base), width: w, height: h)
            c.setFillColor(rgb(color))
            c.fill(rect)
            // Rim light from the sunset.
            c.setFillColor(rgb(layer == 0 ? 0xB03A8C : 0xFF5FA2, layer == 0 ? 0.35 : 0.55))
            c.fill(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2))
            if layer > 0 { drawWindows(c, layer: layer, building: k, rect: rect) }
            if layer > 0, random(layer, k, 4) < 0.35 {
                let antennaX = rect.minX + rect.width * (0.2 + 0.6 * random(layer, k, 5))
                c.setFillColor(rgb(color))
                c.fill(CGRect(x: antennaX - 2, y: rect.maxY, width: 4, height: 60))
                c.saveGState()
                c.setShadow(offset: .zero, blur: 14, color: rgb(0xFF2D55))
                c.setFillColor(rgb(0xFF4D6D))
                c.fillEllipse(in: CGRect(x: antennaX - 5, y: rect.maxY + 56, width: 10, height: 10))
                c.restoreGState()
            }
            if layer == 2, random(layer, k, 6) < 0.6 { drawSign(c, building: k, rect: rect) }
        }
    }

    private func drawWindows(_ c: CGContext, layer: Int, building: Int, rect: CGRect) {
        let size: CGFloat = layer == 2 ? 12 : 6
        let stepX: CGFloat = layer == 2 ? 26 : 14, stepY: CGFloat = layer == 2 ? 30 : 16
        let palette: [UInt32] = [0xFFD27A, 0x6CF0FF, 0xFF8AD8]
        let tint = palette[Int(random(layer, building, 7) * 3)]
        var row = 0
        var y = rect.minY + stepY
        while y < rect.maxY - stepY {
            var column = 0
            var x = rect.minX + stepX * 0.6
            while x < rect.maxX - stepX * 0.6 {
                let lit = random(layer, building, row, column)
                if lit < 0.42 {
                    c.setFillColor(rgb(tint, 0.45 + lit))
                    c.fill(CGRect(x: x, y: y, width: size, height: size * 1.3))
                }
                x += stepX
                column += 1
            }
            y += stepY
            row += 1
        }
    }

    private func drawSign(_ c: CGContext, building: Int, rect: CGRect) {
        let words = ["ARCADE", "HOTEL", "NOODLES", "60 FPS", "NIGHT DRIVE", "PIXEL", "DINER", "TOKYO-3", "CASSETTE", "NEON"]
        let colors: [UInt32] = [0x33F5FF, 0xFF3DCB, 0xFFE14D, 0x7CFF6B]
        let word = words[Int(random(2, building, 8) * Double(words.count))]
        let color = colors[Int(random(2, building, 9) * Double(colors.count))]
        let font = CTFontCreateWithName("AvenirNextCondensed-Heavy" as CFString, 46, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(0xFFFFFF),
        ]))
        c.textMatrix = .identity
        c.textPosition = .zero // Image bounds are measured from the current text position.
        let bounds = CTLineGetImageBounds(line, c)
        let box = CGRect(x: rect.midX - bounds.width / 2 - 22, y: rect.maxY - 120, width: bounds.width + 44, height: 72)
        c.saveGState()
        c.setFillColor(rgb(0x05010D, 0.85))
        c.addPath(CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil))
        c.fillPath()
        c.setShadow(offset: .zero, blur: 24, color: rgb(color))
        c.setStrokeColor(rgb(color))
        c.setLineWidth(4)
        c.addPath(CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil))
        c.strokePath()
        c.setShadow(offset: .zero, blur: 18, color: rgb(color))
        let tinted = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(color),
        ]))
        c.textPosition = CGPoint(x: box.midX - bounds.width / 2 - bounds.minX, y: box.midY - bounds.height / 2 - bounds.minY)
        CTLineDraw(tinted, c)
        c.restoreGState()
    }

    /// Perspective grid. Ground point (x, z) projects to screen x = centre + (x - camera) * 160 / z, so the
    /// lines converge on the horizon and the near ones sweep faster, like a real sideways camera move.
    private func drawGround(_ c: CGContext, pan: Double, time t: Double) {
        let colors = [rgb(0x2A0A4A), rgb(0x0A0218)] as CFArray
        let gradient = CGGradient(colorsSpace: sRGB, colors: colors, locations: [0, 1])!
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: 0, width: CGFloat(width), height: horizon))
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: horizon), end: .zero, options: [])
        c.setShadow(offset: .zero, blur: 10, color: rgb(0xFF2FD0))
        c.setStrokeColor(rgb(0xFF4FD8, 0.85))
        c.setLineWidth(2)
        let centre = Double(width) / 2
        let camera = pan * 1400 / 160
        for j in Int(floor(camera)) - 14...Int(floor(camera)) + 14 {
            let bottomX = centre + (Double(j) - camera) * 160
            c.move(to: CGPoint(x: centre, y: Double(horizon)))
            c.addLine(to: CGPoint(x: bottomX, y: 0))
        }
        let depth = t * 3
        for k in 0..<40 {
            let z = 1 + Double(k) - depth.truncatingRemainder(dividingBy: 1)
            let y = Double(horizon) - Double(horizon) / z
            c.move(to: CGPoint(x: 0, y: y))
            c.addLine(to: CGPoint(x: Double(width), y: y))
        }
        c.strokePath()
        c.restoreGState()
    }

    private func drawStreet(_ c: CGContext, pan: Double) {
        c.setFillColor(rgb(0x07020F, 0.92))
        c.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: streetLevel))
        c.setFillColor(rgb(0x33F5FF, 0.8))
        c.fill(CGRect(x: 0, y: streetLevel - 3, width: CGFloat(width), height: 3))
        // Lane dashes move with the nearest layer.
        let offset = (pan * 1300).truncatingRemainder(dividingBy: 240)
        c.setFillColor(rgb(0xFFE14D, 0.9))
        var x = -offset
        while x < Double(width) {
            c.fill(CGRect(x: x, y: Double(streetLevel) * 0.42, width: 120, height: 8))
            x += 240
        }
    }

    /// A low neon car overtaking the camera, so something moves against the pan.
    private func drawCar(_ c: CGContext, time t: Double) {
        let x = CGFloat(260 + t * 260)
        let y = streetLevel * 0.55
        c.saveGState()
        c.translateBy(x: x, y: y)
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 0, y: 0))
        body.addLine(to: CGPoint(x: 330, y: 0))
        body.addLine(to: CGPoint(x: 360, y: 30))
        body.addLine(to: CGPoint(x: 250, y: 52))
        body.addLine(to: CGPoint(x: 190, y: 92))
        body.addLine(to: CGPoint(x: 90, y: 92))
        body.addLine(to: CGPoint(x: 40, y: 52))
        body.addLine(to: CGPoint(x: 0, y: 46))
        body.closeSubpath()
        c.setFillColor(rgb(0x14052A))
        c.addPath(body)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 22, color: rgb(0xFF3DCB))
        c.setStrokeColor(rgb(0xFF5AD6))
        c.setLineWidth(4)
        c.addPath(body)
        c.strokePath()
        // Windows.
        c.setFillColor(rgb(0x33F5FF, 0.55))
        let glass = CGMutablePath()
        glass.move(to: CGPoint(x: 70, y: 56))
        glass.addLine(to: CGPoint(x: 230, y: 56))
        glass.addLine(to: CGPoint(x: 184, y: 84))
        glass.addLine(to: CGPoint(x: 98, y: 84))
        glass.closeSubpath()
        c.addPath(glass)
        c.fillPath()
        // Tail light and headlight beam.
        c.setShadow(offset: .zero, blur: 26, color: rgb(0xFF2244))
        c.setFillColor(rgb(0xFF3355))
        c.fill(CGRect(x: -2, y: 26, width: 14, height: 14))
        c.setShadow(offset: .zero, blur: 30, color: rgb(0xFFFFFF))
        c.setFillColor(rgb(0xFFF6D0))
        c.fill(CGRect(x: 346, y: 18, width: 12, height: 10))
        c.setShadow(offset: .zero, blur: 0, color: nil)
        // Wheels.
        for wheelX in [CGFloat(70), 270] {
            c.setFillColor(rgb(0x05010D))
            c.fillEllipse(in: CGRect(x: wheelX - 30, y: -30, width: 60, height: 60))
            c.setStrokeColor(rgb(0x33F5FF))
            c.setLineWidth(4)
            c.strokeEllipse(in: CGRect(x: wheelX - 22, y: -22, width: 44, height: 44))
        }
        c.restoreGState()
    }

    private func drawDrone(_ c: CGContext, time t: Double) {
        let x = CGFloat(1500 - t * 220)
        let y = CGFloat(Double(height) * 0.80 + 40 * sin(t * 2.2))
        c.saveGState()
        c.setFillColor(rgb(0x120526))
        c.fill(CGRect(x: x - 60, y: y - 8, width: 120, height: 16))
        c.fill(CGRect(x: x - 22, y: y - 24, width: 44, height: 22))
        c.setShadow(offset: .zero, blur: 16, color: rgb(0x33F5FF))
        c.setFillColor(rgb(0x6CF7FF))
        c.fillEllipse(in: CGRect(x: x - 68, y: y - 6, width: 12, height: 12))
        c.fillEllipse(in: CGRect(x: x + 56, y: y - 6, width: 12, height: 12))
        c.setShadow(offset: .zero, blur: 16, color: rgb(0xFF2D55))
        c.setFillColor(rgb(0xFF4D6D))
        c.fillEllipse(in: CGRect(x: x - 6, y: y - 32, width: 12, height: 12))
        c.restoreGState()
    }

    /// Static overlay, like a game HUD: it should stay razor sharp in the generated frames.
    private func drawHUD(_ c: CGContext) {
        let font = CTFontCreateWithName("AvenirNextCondensed-DemiBold" as CFString, 34, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "128 km/h", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(0xFFFFFF),
        ]))
        let box = CGRect(x: CGFloat(width) - 250, y: 40, width: 200, height: 64)
        c.saveGState()
        c.setFillColor(rgb(0x000000, 0.55))
        c.addPath(CGPath(roundedRect: box, cornerWidth: 12, cornerHeight: 12, transform: nil))
        c.fillPath()
        c.setStrokeColor(rgb(0x33F5FF, 0.9))
        c.setLineWidth(2)
        c.addPath(CGPath(roundedRect: box, cornerWidth: 12, cornerHeight: 12, transform: nil))
        c.strokePath()
        c.textMatrix = .identity
        c.textPosition = .zero // Image bounds are measured from the current text position.
        let bounds = CTLineGetImageBounds(line, c)
        c.textPosition = CGPoint(x: box.midX - bounds.width / 2 - bounds.minX, y: box.midY - bounds.height / 2 - bounds.minY)
        CTLineDraw(line, c)
        c.restoreGState()
    }
}

// MARK: - Pixel buffers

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

/// Tags a buffer as HD video (BT.709), which is what a 1080p capture card delivers.
func tagBT709(_ buffer: CVPixelBuffer) {
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
}

func makeTransferSession() -> VTPixelTransferSession {
    var session: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
    guard let session else { fatalError("Could not create a pixel transfer session") }
    VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
    VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
    VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
    return session
}

func transfer(_ session: VTPixelTransferSession, _ source: CVPixelBuffer, _ destination: CVPixelBuffer) {
    let status = VTPixelTransferSessionTransferImage(session, from: source, to: destination)
    guard status == noErr else { fatalError("Pixel transfer failed: \(status)") }
}

func render(_ scene: Scene, time: Double, into buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let context = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { fatalError("Could not draw into the pixel buffer") }
    scene.draw(context, time: time)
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

// MARK: - Interpolator (same setup as the app's FrameInterpolator, Sources/FrameInterpolator.swift)

/// Generates the middle frame between two real frames with VTLowLatencyFrameInterpolation: 1080p,
/// one interpolated frame, phase 0.5, 50 ms timeout, colour attachments copied from the real frame.
final class Interpolator {
    let configuration: VTLowLatencyFrameInterpolationConfiguration
    private let processor = VTFrameProcessor()
    private let pool: CVPixelBufferPool
    private var clock: Int64 = 0

    init?(width: Int, height: Int) {
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported,
              let configuration = VTLowLatencyFrameInterpolationConfiguration(
                  frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1)
        else { return nil }
        do { try processor.startSession(configuration: configuration) } catch {
            fputs("startSession failed: \(error)\n", stderr)
            return nil
        }
        self.configuration = configuration
        pool = makePool(configuration.destinationPixelBufferAttributes)
    }

    deinit { processor.endSession() }

    /// Returns the generated frame and the time the processor took, in milliseconds.
    func middle(between previous: CVPixelBuffer, and current: CVPixelBuffer) -> (CVPixelBuffer, Double)? {
        let destination = makeBuffer(pool)
        clock += 2
        guard let previousFrame = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: CMTime(value: clock, timescale: 60)),
              let middleFrame = VTFrameProcessorFrame(buffer: destination, presentationTimeStamp: CMTime(value: clock + 1, timescale: 60)),
              let currentFrame = VTFrameProcessorFrame(buffer: current, presentationTimeStamp: CMTime(value: clock + 2, timescale: 60)),
              let parameters = VTLowLatencyFrameInterpolationParameters(
                  sourceFrame: currentFrame, previousFrame: previousFrame, interpolationPhase: [0.5], destinationFrames: [middleFrame])
        else { return nil }
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        let start = DispatchTime.now().uptimeNanoseconds
        processor.process(parameters: parameters) { _, error in
            failure = error
            done.signal()
        }
        if done.wait(timeout: .now() + 0.05) == .timedOut {
            fputs("Interpolation took longer than 50 ms; the app would show the real frame instead.\n", stderr)
            done.wait()
        }
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        if let failure {
            fputs("Interpolation failed: \(failure)\n", stderr)
            return nil
        }
        if let colour = CVBufferCopyAttachments(current, .shouldPropagate) {
            CVBufferSetAttachments(destination, colour, .shouldPropagate)
        }
        return (destination, milliseconds)
    }
}

func fourCC(_ code: UInt32) -> String {
    String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> UInt32($0)) & 0xFF))) })
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
}

// MARK: - Main

let options = Options(CommandLine.arguments)
guard let interpolator = Interpolator(width: width, height: height) else {
    fputs("VTLowLatencyFrameInterpolation is not supported here (needs macOS 26+ on Apple Silicon).\n", stderr)
    exit(1)
}
let formats = interpolator.configuration.supportedPixelFormats.map(fourCC)
print("VTLowLatencyFrameInterpolation: \(width)x\(height), supported pixel formats: \(formats.joined(separator: ", "))")

let source30 = "\(options.outputDirectory)/source30"
let output60 = "\(options.outputDirectory)/output60"
if options.writePNGs {
    for directory in [source30, output60] {
        try? FileManager.default.removeItem(atPath: directory)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }
}

let scene = Scene(speed: options.speed)
let ioSurface: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
let rgbPool = makePool(ioSurface.merging([
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
]) { $1 })
// The app receives "420v" (8-bit 4:2:0, video range) from AVCaptureVideoDataOutput; feed the same here.
let yuvPool = makePool(ioSurface.merging([
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
]) { $1 })
let toYUV = makeTransferSession()
let toRGB = makeTransferSession()
let pngQueue = DispatchQueue(label: "png", attributes: .concurrent)
let pngGroup = DispatchGroup()
let pngLimit = DispatchSemaphore(value: 8)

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

/// Converts a 420v frame back to RGB and writes it as PNG in the background.
func save(_ yuv: CVPixelBuffer, _ path: String) {
    guard options.writePNGs else { return }
    let rgb = makeBuffer(rgbPool)
    transfer(toRGB, yuv, rgb)
    let image = makeImage(rgb)
    pngLimit.wait()
    pngQueue.async(group: pngGroup) {
        writePNG(image, to: path)
        pngLimit.signal()
    }
}

func name(_ index: Int) -> String { String(format: "%04d.png", index) }

var timings: [Double] = []
var failures = 0
var scores: [(generated: Double, repeated: Double, blended: Double)] = []
var previous = capture(0)
save(previous, "\(source30)/\(name(0))")
save(previous, "\(output60)/\(name(0))")
for index in 1..<options.frameCount {
    let current = capture(Double(index) / sourceFPS)
    save(current, "\(source30)/\(name(index))")
    if let (generated, milliseconds) = interpolator.middle(between: previous, and: current) {
        timings.append(milliseconds)
        save(generated, "\(output60)/\(name(index * 2 - 1))")
        let truth = luma(capture((Double(index) - 0.5) / sourceFPS))
        let before = luma(previous), after = luma(current)
        scores.append((psnr(luma(generated), truth), psnr(before, truth), psnr(average(before, after), truth)))
    } else {
        failures += 1
        save(previous, "\(output60)/\(name(index * 2 - 1))")
    }
    save(current, "\(output60)/\(name(index * 2))")
    previous = current
}
pngGroup.wait()

// The first calls include warm-up (model load, buffer allocation); report them separately.
let warmUp = min(3, timings.count)
let steady = Array(timings.dropFirst(warmUp))
print("Generated \(timings.count) middle frames from \(options.frameCount) source frames (\(failures) failed).")
if !steady.isEmpty {
    let mean = steady.reduce(0, +) / Double(steady.count)
    print(String(format: "Interpolation time per frame: mean %.2f ms, median %.2f ms, p95 %.2f ms, max %.2f ms (n = %d, after %d warm-up calls: %@ ms)",
                 mean, percentile(steady, 0.5), percentile(steady, 0.95), steady.max()!, steady.count, warmUp,
                 timings.prefix(warmUp).map { String(format: "%.1f", $0) }.joined(separator: ", ")))
}
if !scores.isEmpty {
    let n = Double(scores.count)
    print(String(format: "Luma PSNR against the true middle frame: generated %.2f dB, repeat previous %.2f dB, 50/50 blend %.2f dB",
                 scores.map(\.generated).reduce(0, +) / n, scores.map(\.repeated).reduce(0, +) / n, scores.map(\.blended).reduce(0, +) / n))
}
if options.writePNGs { print("Wrote \(source30)/ and \(output60)/") }
