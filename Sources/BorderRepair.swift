// Removes the green tint the generator leaves near the picture's edges in a camera turn.

import CoreVideo

/// How green each small block of a 4:2:0 biplanar frame is (`ChromaGrid.cell` chroma samples per side).
/// Green is the colour with the lowest sum of the two chroma components, so that sum measures it.
struct ChromaGrid {
    /// Chroma samples per block side: 4 samples, which is 8 pixels.
    static let cell = 4

    let columns: Int
    let rows: Int
    /// Mean sum of the two chroma components in each block.
    var chromaSum: [UInt16]

    init?(_ frame: CVPixelBuffer) {
        guard CVPixelBufferGetPlaneCount(frame) == 2 else { return nil }
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(frame, 1) else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 1)
        let cell = ChromaGrid.cell
        let columns = CVPixelBufferGetWidthOfPlane(frame, 1) / cell
        let rows = CVPixelBufferGetHeightOfPlane(frame, 1) / cell
        guard columns > 0, rows > 0 else { return nil }
        self.columns = columns
        self.rows = rows
        chromaSum = [UInt16](repeating: 0, count: columns * rows)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        chromaSum.withUnsafeMutableBufferPointer { chromaSum in
            for row in 0..<rows {
                for column in 0..<columns {
                    var sum = 0
                    for y in 0..<cell {
                        let line = bytes + (row * cell + y) * stride + column * cell * 2
                        for x in 0..<(cell * 2) { sum += Int(line[x]) }
                    }
                    chromaSum[row * columns + column] = UInt16(sum / (cell * cell))
                }
            }
        }
    }
}

/// In a camera turn, part of the picture near an edge exists in only one of the two real frames. There the
/// generator mixes in samples from outside the picture, which it reads as zero chroma: a green tint in strips
/// along the edges (seen in GTA VI, 2026-12-09). Luma comes out fine, so only chroma is corrected.
///
/// The correction never invents colour: near the edges, a block of the generated frame with samples greener
/// than every block found around the same place in the two real frames takes the colour those frames have at
/// that place. Real content always exists nearby in one of the real frames, so it is left alone.
enum BorderRepair {
    /// Motion (square root of the change strength) from which the correction is worth its time: below it the
    /// strips are a pixel or two deep.
    static let minimumMotion = 2000.0
    /// Depth of the corrected band along each edge, in blocks (12 blocks are 96 pixels).
    static let bandDepth = 12
    /// How far around a block the real frames are searched, in blocks (8 blocks are 64 pixels: half the motion
    /// between two real frames in the fastest turns measured).
    static let searchRadius = 8
    /// How much greener than the greenest block nearby a sample may be, in levels of the chroma sum: covers the
    /// capture card's noise and the texture inside a block.
    static let margin = 10
    /// Samples beyond the margin that make a block count as faulty (of 16).
    static let faultySamples = 3

    /// Corrects `generated` in place: `previous` and `current` are the two frames it was made from. Returns how
    /// many blocks were corrected. Takes about 3 ms at 1080p, so call it only from `minimumMotion` up.
    @discardableResult
    static func repair(_ generated: CVPixelBuffer, between previous: CVPixelBuffer, and current: CVPixelBuffer) -> Int {
        guard let previousGrid = ChromaGrid(previous), let currentGrid = ChromaGrid(current) else { return 0 }
        let columns = currentGrid.columns, rows = currentGrid.rows, cell = ChromaGrid.cell
        guard previousGrid.columns == columns, previousGrid.rows == rows, CVPixelBufferGetPlaneCount(generated) == 2,
              CVPixelBufferGetWidthOfPlane(generated, 1) / cell == columns,
              CVPixelBufferGetHeightOfPlane(generated, 1) / cell == rows
        else { return 0 }
        let greenest = greenestNearby(previousGrid, currentGrid)

        CVPixelBufferLockBaseAddress(generated, [])
        CVPixelBufferLockBaseAddress(previous, .readOnly)
        CVPixelBufferLockBaseAddress(current, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(current, .readOnly)
            CVPixelBufferUnlockBaseAddress(previous, .readOnly)
            CVPixelBufferUnlockBaseAddress(generated, [])
        }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(generated, 1),
              let previousBase = CVPixelBufferGetBaseAddressOfPlane(previous, 1),
              let currentBase = CVPixelBufferGetBaseAddressOfPlane(current, 1)
        else { return 0 }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(generated, 1)
        let previousStride = CVPixelBufferGetBytesPerRowOfPlane(previous, 1)
        let currentStride = CVPixelBufferGetBytesPerRowOfPlane(current, 1)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let previousBytes = previousBase.assumingMemoryBound(to: UInt8.self)
        let currentBytes = currentBase.assumingMemoryBound(to: UInt8.self)
        // First pass: the blocks of the band with samples greener than anything nearby.
        var isFaulty = [Bool](repeating: false, count: columns * rows)
        func isInBand(_ row: Int, _ column: Int) -> Bool {
            row < bandDepth || row >= rows - bandDepth || column < bandDepth || column >= columns - bandDepth
        }
        for row in 0..<rows {
            for column in 0..<columns where isInBand(row, column) {
                let floor = Int(greenest[row * columns + column]) - margin
                var count = 0
                for y in 0..<cell {
                    let line = bytes + (row * cell + y) * stride + column * cell * 2
                    for x in 0..<cell where Int(line[x * 2]) + Int(line[x * 2 + 1]) < floor { count += 1 }
                }
                isFaulty[row * columns + column] = count >= faultySamples
            }
        }
        // Second pass: those blocks and their neighbours (the tint fades out around its core) take the colour
        // the two real frames have at the same place. Chroma has little detail, so over the generated luma
        // this passes unnoticed.
        var repaired = 0
        for row in 0..<rows {
            for column in 0..<columns where isInBand(row, column) {
                var hasFault = false
                for y in max(0, row - 1)...min(rows - 1, row + 1) {
                    for x in max(0, column - 1)...min(columns - 1, column + 1) where isFaulty[y * columns + x] {
                        hasFault = true
                    }
                }
                guard hasFault else { continue }
                repaired += 1
                for y in 0..<cell {
                    let offset = column * cell * 2
                    let line = bytes + (row * cell + y) * stride + offset
                    let previousLine = previousBytes + (row * cell + y) * previousStride + offset
                    let currentLine = currentBytes + (row * cell + y) * currentStride + offset
                    for x in 0..<(cell * 2) {
                        line[x] = UInt8((Int(previousLine[x]) + Int(currentLine[x]) + 1) / 2)
                    }
                }
            }
        }
        return repaired
    }

    /// Lowest chroma sum of the two real frames within `searchRadius` blocks of each block.
    private static func greenestNearby(_ first: ChromaGrid, _ second: ChromaGrid) -> [UInt16] {
        let columns = first.columns, rows = first.rows, count = columns * rows
        var lowest = [UInt16](repeating: 0, count: count)
        var alongRows = lowest
        lowest.withUnsafeMutableBufferPointer { lowest in
            alongRows.withUnsafeMutableBufferPointer { alongRows in
                for index in 0..<count { lowest[index] = min(first.chromaSum[index], second.chromaSum[index]) }
                // A minimum over a square is a minimum along the rows followed by one along the columns.
                for row in 0..<rows {
                    for column in 0..<columns {
                        var value = UInt16.max
                        for x in max(0, column - searchRadius)...min(columns - 1, column + searchRadius) {
                            value = min(value, lowest[row * columns + x])
                        }
                        alongRows[row * columns + column] = value
                    }
                }
                for row in 0..<rows {
                    for column in 0..<columns {
                        var value = UInt16.max
                        for y in max(0, row - searchRadius)...min(rows - 1, row + searchRadius) {
                            value = min(value, alongRows[y * columns + column])
                        }
                        lowest[row * columns + column] = value
                    }
                }
            }
        }
        return lowest
    }
}
