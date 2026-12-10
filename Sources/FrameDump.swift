// Saves the frames around fast motion as JPEG, to see what the generator does in a camera turn.

import CoreImage
import Foundation

/// With `--dump-frames <directory>`, saves sets of frames whenever motion reaches `minimumMotion`: the previous
/// real frame, the generated frame (when there is one) and the next real frame. It stops after `limit` sets;
/// the `dump` command starts another round.
final class FrameDump {
    static let shared: FrameDump? = arguments.dumpDirectory.map(FrameDump.init)

    /// Motion (square root of the change strength) from which a set is saved.
    static let minimumMotion = 5000.0
    static let limit = 90

    private let directory: URL
    private let context = CIContext()
    private let writeQueue = DispatchQueue(label: "framegen.dump", qos: .utility)
    private var saved = 0
    private var round = 1

    private init(directory: String) {
        self.directory = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    /// Starts another round of `limit` sets. Call on the delivery queue.
    func restart() {
        saved = 0
        round += 1
    }

    /// Call on the delivery queue. `motion` is the change strength; `note` says why there is no generated frame.
    func save(previous: CVPixelBuffer, generated: CVPixelBuffer?, current: CVPixelBuffer, motion: Double,
              sharpness: Double?, note: String = "") {
        let level = motion.squareRoot()
        guard level >= FrameDump.minimumMotion, saved < FrameDump.limit else { return }
        saved += 1
        let sharpnessText = sharpness.map { String(format: "-sharp%.2f", $0) } ?? ""
        let name = String(format: "r%d-%03d-motion%05d", round, saved, Int(level)) + sharpnessText
            + (note.isEmpty ? "" : "-" + note)
        let frames: [(String, CVPixelBuffer?)] = [("a-previous", previous), ("b-generated", generated), ("c-current", current)]
        writeQueue.async {
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return }
            for (suffix, frame) in frames {
                guard let frame else { continue }
                let url = self.directory.appendingPathComponent("\(name)-\(suffix).jpg")
                try? self.context.writeJPEGRepresentation(of: CIImage(cvPixelBuffer: frame), to: url, colorSpace: colorSpace)
            }
        }
    }
}
