// Tests for the cadence and the display queue reserve. Run with ./test.sh from the project folder.

import CoreVideo
import Foundation

var failures = 0

func check(_ condition: Bool, _ text: String) {
    print("\(condition ? "Passed" : "FAILED"): \(text)")
    if !condition { failures += 1 }
}

/// Repeatable random number generator, so the tests always give the same result.
struct SeededRandom {
    var state: UInt64
    mutating func next(_ minimum: Double, _ maximum: Double) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return minimum + (maximum - minimum) * Double(state >> 33) / Double(UInt64(1) << 31)
    }
}

/// A frame is shown when the image passes straight through (not a 30 fps game) or when it is a new frame.
func isShown(_ reading: Cadence.Reading) -> Bool { !reading.isGameAt30 || reading.isNewFrame }

/// Series of a 30 fps game: new frame and duplicate alternate. `stumbles` lists the indices where the game
/// runs one beat late (one extra duplicate) and `skips` the indices where it runs one beat early (one
/// duplicate fewer).
func gameAt30(frames: Int, floor: Double, motion: ClosedRange<Double>, stumbles: Set<Int> = [],
              skips: Set<Int> = []) -> [(change: Double, isNew: Bool)] {
    var random = SeededRandom(state: 7)
    var series: [(Double, Bool)] = []
    var isNew = true
    while series.count < frames {
        let noise = floor * random.next(0.97, 1.03)
        series.append(isNew ? (noise * random.next(motion.lowerBound, motion.upperBound), true) : (noise, false))
        if stumbles.contains(series.count) { series.append((floor * random.next(0.97, 1.03), false)) }
        // On a skip the duplicate disappears: the next new frame arrives right after the previous one.
        if !(isNew && skips.contains(series.count)) { isNew.toggle() }
    }
    return series
}

/// Loads a recording. Each line of the file is the square root of a frame's change strength.
func loadRecording(_ file: String) -> [Double]? {
    guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
    return text.split(separator: "\n").compactMap { Double($0) }.map { $0 * $0 }
}

// MARK: Real recordings

/// Runs a capture card recording through the cadence.
func replay(_ file: String) -> (frames: Int, at30: Int, hiddenWithMotion: Int) {
    guard let series = loadRecording(file) else { return (0, 0, 0) }
    var cadence = Cadence()
    var at30 = 0, hidden = 0
    for (i, change) in series.enumerated() {
        let reading = cadence.read(change)
        if reading.isGameAt30 { at30 += 1 }
        // Reference independent of the classifier: the noise in the second before and the second after this
        // frame (10th percentile of each). The larger one counts, so the duplicate next to a scene cut does
        // not count as motion.
        let before = series[max(0, i - 60)...i].sorted(), after = series[i...min(series.count - 1, i + 60)].sorted()
        let noise = max(before[before.count / 10], after[after.count / 10])
        if !isShown(reading), change > noise * 2 + 50 { hidden += 1 }
    }
    return (series.count, at30, hidden)
}

// One minute of the console menu at 60 fps, with animations that start and stop, recorded from the card on
// 2026-12-08. The previous classifier took 743 of these frames for a 30 fps game and hid frames with motion,
// freezing the image 43 times, for up to 283 ms.
do {
    let r = replay("Tests/data/menu-60fps.txt")
    check(r.frames == 3577, "The menu recording has 3577 frames (\(r.frames))")
    check(r.hiddenWithMotion == 0, "Menu at 60 fps: no frame with motion is hidden (\(r.hiddenWithMotion))")
    check(r.at30 * 100 < r.frames, "Menu at 60 fps: less than 1% of frames taken for a 30 fps game (\(r.at30) of \(r.frames))")
}

// Two minutes of the game at 30 fps, with busy scenes, nearly still scenes, cuts and a loading screen,
// recorded from the card on 2026-12-08. The previous classifier hid frames with motion, freezing the image
// 17 times, for up to 200 ms.
do {
    let r = replay("Tests/data/game-30fps.txt")
    check(r.frames == 7097, "The game recording has 7097 frames (\(r.frames))")
    // The only hidden frame is the second one of a 60 fps fade to the loading screen, while the cadence has
    // not yet noticed that the game left 30 fps: 17 ms of repeated image during a scene change.
    check(r.hiddenWithMotion <= 1, "Game at 30 fps: at most one frame with motion hidden, at a scene change (\(r.hiddenWithMotion))")
    check(r.at30 * 100 >= r.frames * 85, "Game at 30 fps: generation on for at least 85% of frames (\(r.at30) of \(r.frames))")
}

// Two minutes of a heavy stretch of the game, where the console drops to 27 frames per second on average
// without the card repeating anything, recorded on 2026-12-08. With one generated frame per game frame, the
// display repeated an image on 10% of refreshes.

/// Images delivered to the display per refresh. Below 1 the display repeats an image; above 1 there is a
/// surplus that gets dropped.
func imagesPerRefresh(_ file: String, fixedGenerated: Int? = nil) -> Double {
    guard let series = loadRecording(file) else { return 0 }
    var cadence = Cadence()
    var images = 0
    for change in series {
        let reading = cadence.read(change)
        if !reading.isGameAt30 {
            images += 1
        } else if reading.isNewFrame {
            images += 1 + (fixedGenerated ?? reading.generatedFrameCount)
        }
    }
    return Double(images) / Double(series.count)
}

do {
    let before = imagesPerRefresh("Tests/data/game-slow.txt", fixedGenerated: 1)
    let now = imagesPerRefresh("Tests/data/game-slow.txt")
    check(before < 0.91, "Slow game, old rule: the display had no new image on 9% or more of refreshes (\(String(format: "%.3f", before)) images per refresh)")
    check(now > 0.985 && now < 1.01, "Slow game: one new image per refresh (\(String(format: "%.3f", now)))")
}
do {
    // In the 30 fps game the delays come from the card, which repeats a frame and compensates right after.
    // No surplus image may build up there.
    let now = imagesPerRefresh("Tests/data/game-30fps.txt")
    check(now > 0.985 && now < 1.01, "Game at 30 fps: still one image per refresh, no surplus (\(String(format: "%.3f", now)))")
}
do {
    var cadence = Cadence()
    var generated: [Int] = []
    // 30 fps, then an interval stretched by the game (two noisy duplicates) and one stretched by the card
    // (duplicate and exact repeat). The last four new frames are: the one that opens the game's interval (on
    // time), the one that arrives after it (late, gets two), the one that opens the card's interval and the
    // one that arrives after it.
    // Built in steps: one long `+` chain is too slow for the type checker on CI runners.
    var series: [Double] = Array(repeating: [900_000.0, 21_000.0], count: 20).flatMap { $0 }
    let tail: [[Double]] = [[900_000, 21_000, 21_500], [900_000, 21_000], [900_000, 21_000, 0], [900_000, 21_000]]
    for part in tail { series.append(contentsOf: part) }
    for change in series {
        let reading = cadence.read(change)
        if reading.isGameAt30, reading.isNewFrame { generated.append(reading.generatedFrameCount) }
    }
    check(Array(generated.suffix(4)) == [1, 2, 1, 1], "Frame delayed by the game gets two generated frames; delayed by the card, one (\(generated.suffix(4)))")
}

// MARK: Display queue reserve

do {
    // Normal surplus with the reserve on: 2, 1, 2, 1. Nothing to do.
    var reserve = Reserve()
    var trims = 0
    for i in 0..<600 { trims += reserve.recordPull(remaining: 2 - i % 2) }
    check(trims == 0 && !reserve.requestExtraFrame(motion: 0), "Reserve in place: neither trims nor asks for an extra frame (\(trims) trims)")
}
do {
    // The reserve is gone (surplus 1, 0, 1, 0): ask for one extra generated frame, only once, and wait for
    // the effect before asking again.
    var reserve = Reserve()
    var requests = 0
    for i in 0..<Reserve.window { _ = reserve.recordPull(remaining: 1 - i % 2) }
    if reserve.requestExtraFrame(motion: 0) { requests += 1 }
    if reserve.requestExtraFrame(motion: 0) { requests += 1 }
    for i in 0..<600 {
        _ = reserve.recordPull(remaining: 2 - i % 2)
        if reserve.requestExtraFrame(motion: 0) { requests += 1 }
    }
    check(requests == 1, "Empty reserve: asks for one extra generated frame, once (\(requests))")
}
do {
    // During a camera pan (strong motion) the extra frame would come out blurred: the request waits for a
    // calm frame.
    var reserve = Reserve()
    for i in 0..<Reserve.window { _ = reserve.recordPull(remaining: 1 - i % 2) }
    let duringPan = reserve.requestExtraFrame(motion: 4000 * 4000)
    let whenCalm = reserve.requestExtraFrame(motion: 300 * 300)
    check(!duringPan && whenCalm, "Empty reserve during a camera pan: waits for a calm frame to refill (\(duringPan), \(whenCalm))")
}
do {
    // One surplus image (3, 2, 3, 2) is trimmed after 10 s; two surplus images (4, 3, 4, 3) go in the first window.
    var one = Reserve(), two = Reserve()
    var trimsIn9s = 0, trimsIn11s = 0, trimsInWindow = 0
    for i in 0..<660 {
        let trim = one.recordPull(remaining: 3 - i % 2)
        trimsIn11s += trim
        if i < 540 { trimsIn9s += trim }
    }
    for i in 0..<Reserve.window { trimsInWindow += two.recordPull(remaining: 4 - i % 2) }
    check(trimsIn9s == 0 && trimsIn11s == 1 && trimsInWindow == 1, "Surplus images: one goes after 10 s, two go right away (\(trimsIn9s), \(trimsIn11s), \(trimsInWindow))")
}
do {
    // With the reserve off, the queue normally empties (1, 0, 1, 0), and that is not a shortage.
    var reserve = Reserve()
    reserve.isEnabled = false
    for i in 0..<600 { _ = reserve.recordPull(remaining: 1 - i % 2) }
    check(!reserve.requestExtraFrame(motion: 0), "Reserve off: an emptying queue does not ask for an extra frame")
}

/// Runs a recording through the cadence and the display queue, one display refresh per capture card frame,
/// and counts the refreshes without a new image and the dropped images, after 5 s of settling. A frame's
/// images are ready on the next refresh; with two generated frames, the second one and the real frame wait
/// for the refresh after that.
func simulate(_ file: String, refill: Bool) -> (empty: Int, dropped: Int, extras: Int) {
    guard let series = loadRecording(file) else { return (-1, -1, -1) }
    var cadence = Cadence(), reserve = Reserve()
    var queue = 0, empty = 0, dropped = 0, extras = 0
    var arriving = [Int](repeating: 0, count: series.count + 3)
    for (i, change) in series.enumerated() {
        queue += arriving[i]
        if queue > 0 { queue -= 1 } else if i >= 300 { empty += 1 }
        let trim = min(reserve.recordPull(remaining: queue), queue)
        queue -= trim
        if i >= 300 { dropped += trim }

        let reading = cadence.read(change)
        guard reading.isGameAt30 else { arriving[i + 1] += 1; continue }
        guard reading.isNewFrame else { continue }
        var generated = reading.generatedFrameCount
        if generated == 1, refill, reserve.requestExtraFrame(motion: change) { generated = 2; extras += 1 }
        if generated == 2 { arriving[i + 1] += 1; arriving[i + 2] += 2 } else { arriving[i + 1] += 1 + generated }
    }
    return (empty, dropped, extras)
}

// Three minutes of the game at 30 fps in which the card repeated 26 frames, half of them without
// compensating afterwards, recorded on 2026-12-08. In the app, those three minutes had 20 refreshes with a
// repeated image and 7 dropped images.
do {
    let without = simulate("Tests/data/game-card-repeats.txt", refill: false)
    let with = simulate("Tests/data/game-card-repeats.txt", refill: true)
    check(without.empty >= 8, "Card repeating, no refill: the simulation reproduces the repeated images (\(without.empty) repeated, \(without.dropped) dropped)")
    check(with.empty <= 2 && with.dropped <= without.dropped + 2, "Card repeating, with refill: almost no repeated image (\(with.empty) repeated, \(with.dropped) dropped, \(with.extras) extra generated)")
}
for file in ["Tests/data/game-30fps.txt", "Tests/data/game-slow.txt"] {
    let without = simulate(file, refill: false), with = simulate(file, refill: true)
    check(with.empty <= without.empty && with.dropped <= without.dropped + 2, "\(file): refill does not make it worse (repeated \(without.empty) → \(with.empty), dropped \(without.dropped) → \(with.dropped), \(with.extras) extra generated)")
}

// MARK: Synthetic series

func evaluate(_ series: [(change: Double, isNew: Bool)], warmUp: Int = 40) -> (at30: Int, errors: Int, total: Int) {
    var cadence = Cadence()
    var at30 = 0, errors = 0, total = 0
    for (i, frame) in series.enumerated() {
        let reading = cadence.read(frame.change)
        guard i >= warmUp else { continue }
        total += 1
        if reading.isGameAt30 { at30 += 1 }
        if reading.isNewFrame != frame.isNew { errors += 1 }
    }
    return (at30, errors, total)
}

do {
    let r = evaluate(gameAt30(frames: 600, floor: 68_000, motion: 4...120))
    check(r.at30 == r.total && r.errors == 0, "Game at 30 fps with lots of motion: generation on all the time, no errors (\(r.at30) of \(r.total), \(r.errors) errors)")
}
do {
    let r = evaluate(gameAt30(frames: 600, floor: 68_000, motion: 1.6...2.5))
    check(r.at30 == r.total && r.errors == 0, "Game at 30 fps with little motion: generation on all the time, no errors (\(r.at30) of \(r.total), \(r.errors) errors)")
}
do {
    // One stumble every 40 frames is more than the repeat the card emits every 5 s.
    let r = evaluate(gameAt30(frames: 600, floor: 68_000, motion: 4...120, stumbles: Set(stride(from: 45, to: 600, by: 40))))
    check(r.at30 == r.total && r.errors == 0, "Game at 30 fps with stumbles: generation stays on, no errors (\(r.at30) of \(r.total), \(r.errors) errors)")
}
do {
    // The real game runs one beat late and one beat early shortly after, once or twice per second, with the
    // same motion in every frame. Both back-to-back frames of the early beat must count as new.
    let series = gameAt30(frames: 600, floor: 21_000, motion: 180...190, stumbles: Set(stride(from: 45, to: 600, by: 40)),
                          skips: Set(stride(from: 55, to: 600, by: 40)))
    let r = evaluate(series)
    check(r.at30 == r.total && r.errors == 0, "Game at 30 fps running late and early: generation on, every new frame recognized (\(r.at30) of \(r.total), \(r.errors) errors)")
}
do {
    // A duplicate with above-normal noise right after a new frame must not count as a game frame.
    var series = gameAt30(frames: 600, floor: 21_000, motion: 180...190)
    for i in stride(from: 61, to: 600, by: 20) where !series[i].isNew { series[i].change = 21_000 * 1.6 }
    let r = evaluate(series)
    check(r.at30 == r.total && r.errors == 0, "Duplicate with high noise: still a duplicate (\(r.at30) of \(r.total), \(r.errors) errors)")
}
do {
    // Game at 24 fps: five display refreshes for every two frames (new, duplicate, new, duplicate, duplicate).
    var random = SeededRandom(state: 3)
    let series = (0..<600).map { i -> (change: Double, isNew: Bool) in
        let isNew = i % 5 == 0 || i % 5 == 2
        return (68_000 * random.next(0.97, 1.03) * (isNew ? random.next(4, 120) : 1), isNew)
    }
    let r = evaluate(series)
    check(r.at30 == r.total && r.errors == 0, "Game dropping to 24 fps: generation stays on, no errors (\(r.at30) of \(r.total), \(r.errors) errors)")
}
do {
    var random = SeededRandom(state: 5)
    let r = evaluate((0..<600).map { _ in (change: 68_000 * random.next(0.97, 1.03), isNew: false) })
    check(r.at30 == 0, "Still screen: never taken for a 30 fps game (\(r.at30) of \(r.total))")
}
do {
    // Worst case for chance: 60 thousand frames of motion with no relation between one frame and the next.
    var random = SeededRandom(state: 9)
    let r = evaluate((0..<60_000).map { _ in (change: 68_000 * random.next(4, 120), isNew: true) })
    check(r.at30 * 2000 < r.total, "Random motion at 60 fps: less than 0.05% taken for a 30 fps game (\(r.at30) of \(r.total))")
}
do {
    // Camera panning at 60 fps at nearly constant speed, with 20% variation from one frame to the next.
    var random = SeededRandom(state: 11)
    let r = evaluate((0..<60_000).map { _ in (change: 68_000 * 30 * random.next(0.8, 1.2), isNew: true) })
    check(r.at30 * 2000 < r.total, "Camera pan at 60 fps: less than 0.05% taken for a 30 fps game (\(r.at30) of \(r.total))")
}
do {
    // Scene cut in a 30 fps game: the card's noise triples or drops to a third from one frame to the next.
    for (before, after) in [(68_000.0, 204_000.0), (204_000.0, 68_000.0)] {
        let series = gameAt30(frames: 300, floor: before, motion: 4...120) + gameAt30(frames: 300, floor: after, motion: 4...120)
        var cadence = Cadence()
        var withoutGeneration = 0, hidden = 0
        for (i, frame) in series.enumerated() {
            let reading = cadence.read(frame.change)
            if i >= 300, !reading.isGameAt30 { withoutGeneration += 1 }
            if !isShown(reading), frame.isNew { hidden += 1 }
        }
        check(withoutGeneration <= 30 && hidden == 0, "Scene cut with noise from \(Int(before)) to \(Int(after)): generation returns within half a second, no new frame hidden (\(withoutGeneration) frames without generation, \(hidden) hidden)")
    }
}
do {
    // A busy scene that suddenly calms down, still at 30 fps: motion drops 30x from one frame to the next.
    let series = gameAt30(frames: 300, floor: 68_000, motion: 60...120) + gameAt30(frames: 300, floor: 68_000, motion: 2...4)
    var cadence = Cadence()
    var hidden = 0
    for frame in series where !isShown(cadence.read(frame.change)) && frame.isNew { hidden += 1 }
    check(hidden == 0, "Busy scene that calms down: no new frame is hidden (\(hidden))")
}

do {
    // The generator's fault in a camera turn: a green strip along the top edge of the generated frame, over
    // grey asphalt. Real green content (a lawn that is in both real frames) must stay as it is.
    func frame(chroma: (_ x: Int, _ y: Int) -> (UInt8, UInt8)) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
        let made = buffer!
        CVPixelBufferLockBaseAddress(made, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(made, 0)!
        memset(luma, 90, CVPixelBufferGetBytesPerRowOfPlane(made, 0) * 1080)
        let bytes = CVPixelBufferGetBaseAddressOfPlane(made, 1)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(made, 1)
        for y in 0..<540 {
            for x in 0..<960 {
                let (cb, cr) = chroma(x, y)
                bytes[y * stride + x * 2] = cb
                bytes[y * stride + x * 2 + 1] = cr
            }
        }
        CVPixelBufferUnlockBaseAddress(made, [])
        return made
    }
    func chroma(of frame: CVPixelBuffer, x: Int, y: Int) -> (Int, Int) {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddressOfPlane(frame, 1)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 1)
        return (Int(bytes[y * stride + x * 2]), Int(bytes[y * stride + x * 2 + 1]))
    }
    // Grey everywhere, with a lawn on the left third of the picture.
    let scene: (Int, Int) -> (UInt8, UInt8) = { x, _ in x < 320 ? (108, 118) : (128, 128) }
    let previous = frame(chroma: scene), current = frame(chroma: scene)
    let generated = frame { x, y in y < 12 && x >= 400 ? (70, 60) : scene(x, y) }
    let repaired = BorderRepair.repair(generated, between: previous, and: current)
    let strip = chroma(of: generated, x: 700, y: 5), lawn = chroma(of: generated, x: 100, y: 5)
    let middle = chroma(of: generated, x: 480, y: 270)
    check(repaired > 0 && strip == (128, 128), "Green strip on the top edge of a generated frame goes back to the real colour (\(strip), \(repaired) blocks)")
    check(lawn == (108, 118) && middle == (128, 128), "Real green near the edge and the middle of the picture are left alone (\(lawn), \(middle))")
    let clean = frame(chroma: scene)
    check(BorderRepair.repair(clean, between: previous, and: current) == 0, "A generated frame without the fault is not touched")
}

print(failures == 0 ? "All tests passed." : "\(failures) test(s) failed.")
exit(failures == 0 ? 0 : 1)
