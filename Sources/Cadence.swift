// Cadence: detects whether the game runs at 30 fps inside the console's 60 fps signal (every frame arrives
// twice) and whether the current frame is new or a duplicate of the previous one, using only how strongly the
// image changed between frames.

/// Reads the sequence of changes between consecutive frames and classifies each frame.
///
/// A frame's change is the sum of squared luma differences against the previous frame. A duplicate is never
/// identical: the capture card adds noise that varies from scene to scene but is nearly the same between
/// neighboring duplicates. That noise is the floor. A frame is called a duplicate only when its change sits
/// right on the floor, and the game is only considered to run at 30 fps when new frames and duplicates
/// alternate and the duplicates all have the same strength. This way a frame with real motion is not thrown
/// away just because its motion is small compared with what came before.
struct Cadence {
    struct Reading {
        /// The signal alternates new frame and duplicate: the game runs at 30 fps and a generated frame fits
        /// between new ones.
        let isGameAt30: Bool
        /// The frame changed beyond the capture card's noise.
        let isNewFrame: Bool
        /// How many generated frames fit before this new game frame. Zero outside 30 fps play.
        var generatedFrameCount = 0
    }

    /// How far the change must exceed the floor for the frame to count as new.
    static let noiseMargin = 1.3
    /// How much the strongest duplicate in the window may exceed the weakest. In the measured game, neighboring
    /// duplicates differ by up to 1.4x; the weak frames of 60 fps motion usually differ much more.
    static let duplicateSpread = 1.5
    /// A change below this is an exact repeat, which the card emits every 5 s and which says nothing about the noise.
    static let exactRepeatThreshold = 50.0
    /// Frames used to measure the floor: 0.4 s, during which a 30 fps game sends 12 duplicates.
    static let noiseFloorWindow = 24
    /// Frames used to recognize the new/duplicate alternation.
    static let alternationWindow = 16
    /// Frames that must arrive before any conclusion.
    static let minimumFrames = 12
    /// Alternation breaks accepted in the window. Four keep generation on with the game dropping to about 24 fps.
    static let acceptedBreaks = 4
    /// When the game runs one beat early, two new frames arrive back to back, and the second carries as much
    /// motion as the first (measured: 0.97x to 1.03x). Below this fraction the second is a duplicate with
    /// above-normal noise, and treating it as a game frame would put two extra images on screen.
    static let backToBackMotionRatio = 0.6
    /// Above this interval between new frames (in display refreshes) there was a stall, and nothing is generated.
    static let maxIntervalForGeneration = 5

    private var changes: [Double] = []
    private var aboveFloor: [Bool] = []
    private var previousWasNew = false
    private var lastNewChange = 0.0
    private var framesSinceNew = 0
    private var exactRepeatSinceNew = false

    /// Takes the change of the frame that just arrived relative to the previous one.
    mutating func read(_ change: Double) -> Reading {
        framesSinceNew += 1
        if change < Cadence.exactRepeatThreshold { exactRepeatSinceNew = true }
        changes.append(change)
        if changes.count > Cadence.noiseFloorWindow { changes.removeFirst() }
        // Without enough frames to measure the floor, everything passes through as a new frame.
        guard changes.count >= Cadence.minimumFrames else { return Reading(isGameAt30: false, isNewFrame: true) }

        // The floor is the typical change of the duplicates. At 30 fps half the window is duplicates, so the
        // 25th percentile always falls among them, even with an exact repeat in the middle.
        let floor = changes.sorted()[changes.count / 4]
        let isAboveFloor = change > floor * Cadence.noiseMargin + Cadence.exactRepeatThreshold
        let isNewFrame = isAboveFloor && !(previousWasNew && change < lastNewChange * Cadence.backToBackMotionRatio)
        previousWasNew = isNewFrame
        let interval = framesSinceNew, hadExactRepeat = exactRepeatSinceNew
        if isNewFrame {
            lastNewChange = change
            framesSinceNew = 0
            exactRepeatSinceNew = false
        }

        aboveFloor.append(isAboveFloor)
        if aboveFloor.count > Cadence.alternationWindow { aboveFloor.removeFirst() }
        guard aboveFloor.count >= Cadence.minimumFrames else { return Reading(isGameAt30: false, isNewFrame: isNewFrame) }

        // A 30 fps game is the alternation new, duplicate, new, duplicate. A 60 fps menu (all new), a still
        // screen (all duplicates) and an animation that starts or stops (blocks of new and blocks of
        // duplicates) hardly alternate.
        var flips = 0
        for i in 1..<aboveFloor.count where aboveFloor[i] != aboveFloor[i - 1] { flips += 1 }
        guard flips >= aboveFloor.count - 1 - Cadence.acceptedBreaks else {
            return Reading(isGameAt30: false, isNewFrame: isNewFrame)
        }

        // Irregular 60 fps motion also alternates now and then, but its weakest frames have scattered
        // strengths. Real duplicates all sit together on the floor.
        let duplicates = zip(changes.suffix(aboveFloor.count), aboveFloor)
            .filter { !$1 && $0 > Cadence.exactRepeatThreshold }.map { $0.0 }
        let clustered = (duplicates.max() ?? 0) <= (duplicates.min() ?? 0) * Cadence.duplicateSpread
        let generated = clustered && isNewFrame
            ? Cadence.generatedFrameCount(interval: interval, hadExactRepeat: hadExactRepeat) : 0
        return Reading(isGameAt30: clustered, isNewFrame: isNewFrame, generatedFrameCount: generated)
    }

    /// How many generated frames accompany a new frame that arrived `interval` display refreshes after the
    /// previous one. The normal at 30 fps is 2, with room for one generated frame. With 3 there are two cases,
    /// both measured:
    /// - The card repeated an identical frame. The game was not late and the card compensates by skipping a
    ///   duplicate right after, so a single generated frame follows and the display queue's reserve covers
    ///   the difference.
    /// - Without a repeat, the game itself dropped below 30 fps. There are three refreshes to fill, so two
    ///   generated frames go out; without them the display repeats an image on every late frame.
    static func generatedFrameCount(interval: Int, hadExactRepeat: Bool) -> Int {
        if interval > maxIntervalForGeneration { return 0 }
        return interval == 3 && !hadExactRepeat ? 2 : 1
    }
}
