// Cheap measurements on the luma plane of a frame: change between frames, brightness and sharpness.

import CoreVideo

/// Luma sample of a frame (one point every 8 pixels), used to measure how much the next frame changed.
struct LumaSample {
    var points: [UInt8]

    init(_ frame: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let width = CVPixelBufferGetWidthOfPlane(frame, 0), height = CVPixelBufferGetHeightOfPlane(frame, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        points = []
        guard let base = CVPixelBufferGetBaseAddressOfPlane(frame, 0)?.assumingMemoryBound(to: UInt8.self) else { return }
        points.reserveCapacity((width / 8 + 1) * (height / 8 + 1))
        var y = 4
        while y < height {
            var x = 4
            while x < width { points.append(base[y * bytesPerRow + x]); x += 8 }
            y += 8
        }
    }

    /// Average luma of the frame, from 0 to 255. Video black sits at 16.
    var averageLuma: Double {
        points.isEmpty ? 0 : Double(points.reduce(0) { $0 + Int($1) }) / Double(points.count)
    }

    /// Summary of luma levels: minimum, maximum, and how many points sit at each dark level (0 to 39).
    var levelSummary: String {
        guard let minimum = points.min(), let maximum = points.max() else { return "" }
        var dark = [Int](repeating: 0, count: 40)
        var bright = 0
        for point in points {
            if point < 40 { dark[Int(point)] += 1 }
            if point > 235 { bright += 1 }
        }
        return "Luma \(minimum) to \(maximum), above 235: \(bright), dark 0-39: \(dark.map(String.init).joined(separator: " "))"
    }

    /// Returns the change strength between two frames (sum of squared luma differences) and the mean luma change.
    func difference(from other: LumaSample) -> (strength: Double, meanLumaChange: Double) {
        guard points.count == other.points.count, !points.isEmpty else { return (0, 255) }
        var squares = 0, sum = 0
        for i in 0..<points.count {
            let d = abs(Int(points[i]) - Int(other.points[i]))
            sum += d
            squares += d * d
        }
        return (Double(squares), Double(sum) / Double(points.count))
    }
}

/// How much fine detail the frame has: the mean luma difference between neighboring pixels, on one row in
/// eight. Used to compare a generated frame with the two real frames it came from: when the generator loses
/// track of motion that is too large, it returns a washed-out image with much less detail than the real ones.
func sharpness(of frame: CVPixelBuffer) -> Double {
    CVPixelBufferLockBaseAddress(frame, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
    let width = CVPixelBufferGetWidthOfPlane(frame, 0), height = CVPixelBufferGetHeightOfPlane(frame, 0)
    let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
    guard let base = CVPixelBufferGetBaseAddressOfPlane(frame, 0)?.assumingMemoryBound(to: UInt8.self),
          width > 32, height > 32
    else { return 0 }
    var sum = 0, count = 0
    var y = 16
    while y < height - 16 {
        let row = base + y * bytesPerRow
        var x = 16
        while x < width - 17 {
            sum += abs(Int(row[x + 1]) - Int(row[x]))
            x += 2
        }
        count += (width - 33) / 2 + 1
        y += 8
    }
    return count > 0 ? Double(sum) / Double(count) : 0
}
