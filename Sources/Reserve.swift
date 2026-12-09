// Reserve: manages how many images wait in the display queue.

/// Tracks the display queue's surplus and tells when an image is missing or left over.
///
/// The display pulls one image per refresh. With the reserve on, one image should normally remain after each
/// pull: it covers a frame that arrives one refresh late. The capture card repeats a frame every few seconds,
/// and half the time it does not compensate afterwards; then the reserve is gone, and the next delay would
/// make the display repeat an image. Instead of waiting for that, this controller asks for one extra
/// generated frame on the next game frame: motion slows down for 50 ms and the reserve comes back without a
/// repeated image. Anything beyond the reserve is trimmed, because each extra image adds 17 ms of input lag.
struct Reserve {
    /// Display refreshes per evaluation: half a second. The card compensates only 44% of its repeats, taking
    /// up to 5 s, so waiting for it is not worth it: refilling right away and keeping any extra image that
    /// shows up gave the fewest stutters in a simulation of 3.8 h of play (5.1 per minute, versus 10.6
    /// without refilling).
    static let window = 30
    /// Consecutive evaluations with one surplus image before trimming it: 10 s. The surplus is usually used up
    /// before that by the card's next repeat; trimming after 3 s threw away 2.7 images per minute.
    static let windowsBeforeTrim = 20
    /// Refreshes ignored after a request, while the extra frame has not reached the queue yet.
    static let requestSettleRefreshes = 4
    /// Change strength up to which a frame counts as calm (a typical difference of 5 luma levels). The extra
    /// frame is generated from another generated frame, and in strong motion, such as a camera pan, it comes
    /// out blurred; this was seen in play on 2026-12-09. Half of the game's frames are calm, and after the
    /// reserve runs out a calm frame shows up within 1.7 s 75% of the time.
    static let calmMotion = 900.0 * 900.0

    /// With the reserve off, the queue normally empties on every pull.
    var isEnabled = true

    private var sum = 0
    private var pulls = 0
    private var isShort = false
    private var surplusWindows = 0

    /// Called on every display refresh with how many images remained in the queue after the pull.
    /// Returns how many images to drop from the queue.
    mutating func recordPull(remaining: Int) -> Int {
        pulls += 1
        guard pulls > 0 else { return 0 }
        sum += remaining
        guard pulls >= Reserve.window else { return 0 }

        // Frames enter two at a time, so the surplus swings between two neighboring values: 2 and 1 with the
        // reserve in place (average 1.5), 1 and 0 without it (0.5), 3 and 2 with one extra image (2.5). The
        // average separates the three cases even when images enter the queue right at pull time.
        let average = Double(sum) / Double(pulls), normal = isEnabled ? 1.5 : 0.5
        sum = 0
        pulls = 0
        isShort = average < normal - 0.75
        surplusWindows = average > normal + 0.75 ? surplusWindows + 1 : 0
        let trim = average > normal + 1.75 || surplusWindows >= Reserve.windowsBeforeTrim
        if trim { surplusWindows = 0 }
        return trim ? 1 : 0
    }

    /// Called when a game frame is about to get a single generated frame, with that frame's change strength.
    /// True asks for one extra generated frame, which refills the reserve; it is only granted on a calm frame,
    /// and the next request only after a fresh evaluation.
    mutating func requestExtraFrame(motion: Double) -> Bool {
        guard isShort, motion < Reserve.calmMotion else { return false }
        isShort = false
        sum = 0
        pulls = -Reserve.requestSettleRefreshes
        return true
    }
}
