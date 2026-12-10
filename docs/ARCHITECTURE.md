# Architecture

FrameGen shows the picture of a USB capture card full screen and inserts generated frames between the frames of a 30 fps source, so that a console game appears at 60 fps on a Mac. This document explains how the pipeline works and why it is built the way it is. Measured numbers are collected in [MEASUREMENTS.md](MEASUREMENTS.md). The tested setup is described in [HARDWARE.md](HARDWARE.md).

## Contents

- [Overview](#overview)
- [Source layout](#source-layout)
- [Threads and queues](#threads-and-queues)
- [Measuring change between frames](#measuring-change-between-frames)
- [Cadence detection](#cadence-detection)
- [How many frames are generated](#how-many-frames-are-generated)
- [Reserve and refill](#reserve-and-refill)
- [Fast-motion cutoff](#fast-motion-cutoff)
- [Border repair](#border-repair)
- [Frame generation](#frame-generation)
- [Drawing, colour and MetalFX](#drawing-colour-and-metalfx)
- [Diagnostics](#diagnostics)
- [Tests](#tests)

## Overview

A console that renders at 30 fps still sends a 60 Hz signal, so every game frame arrives twice. The capture card adds a small amount of noise to every frame, which means the second copy is never bit-identical to the first. FrameGen therefore has to answer three questions for every frame that arrives:

1. Is the game running at 30 fps at all (a new frame alternating with a copy)?
2. Is this frame new, or a copy of the previous one?
3. If it is new, how many generated frames fit between it and the previous new frame?

The answers come from `Sources/Cadence.swift`, which looks only at how much each frame differs from the one before it. Generation uses Apple's `VTLowLatencyFrameInterpolation` from VideoToolbox, which needs no data from the game (no motion vectors, no depth). Drawing uses Metal, with MetalFX spatial upscaling when the display has more pixels than the video.

```mermaid
flowchart TD
    card["USB capture card<br/>1920x1080, 60 fps, yuvs"] --> cap

    subgraph captureQ["Capture queue (classify only)"]
        cap["Frame arrives<br/>sample luma, compare with previous frame"] --> cad{"Cadence.read:<br/>30 fps game?"}
        cad -- "No (menu at 60, still image)" --> pass["Pass the frame straight through"]
        cad -- "Yes, copy" --> drop["Drop it: nothing new to show"]
        cad -- "Yes, new frame" --> cut{"Scene cut,<br/>or motion above<br/>motionLimit?"}
        cut -- "Yes" --> none["0 generated frames"]
        cut -- "No" --> count["Cadence.generatedFrameCount:<br/>1 or 2"]
    end

    pass --> dq
    none --> dq
    count --> dq

    subgraph deliveryQ["Delivery queue (interpolates)"]
        dq["Dispatch"] --> req{"Generated frames<br/>requested?"}
        req -- "0" --> q
        req -- "1 or 2" --> back{"More than 2 frames<br/>waiting?"}
        back -- "Yes" --> skip["No generated frame<br/>the real frame goes alone"]
        back -- "No" --> refill{"1 frame requested<br/>and Reserve asks<br/>for a refill?"}
        refill -- "Yes, calm frame" --> two["Generate 2"]
        refill -- "No" --> gen["Generate 1 or 2<br/>VTLowLatencyFrameInterpolation<br/>phase 0.5, 50 ms timeout"]
        two --> chk
        gen --> chk{"Generated frame dark<br/>or too soft?"}
        chk -- "Yes" --> skip
        chk -- "No" --> q
        skip --> q
    end

    q[("Display queue<br/>max 6 images")]

    subgraph displayT["Display link thread (one frame per refresh)"]
        dl["CAMetalDisplayLink<br/>or CADisplayLink + nextDrawable"] --> pull["Pull one image<br/>queue empty: redraw previous"]
        pull --> res["Reserve.recordPull:<br/>trim excess, flag shortage"]
        pull --> draw["Metal: BT.709 to RGB<br/>MetalFX upscale<br/>copy to drawable"]
    end

    q --> dl
    res -. "refill request" .-> refill
    draw --> tv["Display"]
```

## Source layout

| File | Role |
| --- | --- |
| `Sources/main.swift` | Entry point: starts the app. |
| `Sources/Arguments.swift` | Command-line options: `--list`, `--mode WxH`, `--diagnostics <file>`, `--dump-frames <directory>`. |
| `Sources/CaptureDevices.swift` | Discovers capture cards, lists their modes, picks the best mode, pairs the card's USB audio input. |
| `Sources/Cadence.swift` | The `Cadence` type: decides whether the game runs at 30 fps and whether a frame is new or a copy. No dependencies. |
| `Sources/Reserve.swift` | The `Reserve` type: tracks the spare image in the display queue and asks for a refill or a trim. No dependencies. |
| `Sources/BorderRepair.swift` | `BorderRepair`: removes the green tint the generator leaves near the picture's edges in a camera turn. |
| `Sources/FrameDump.swift` | `FrameDump`: with `--dump-frames`, saves the real and generated frames of fast motion as JPEG. |
| `Sources/FrameAnalysis.swift` | Cheap probes on the luma plane: the 8-pixel sample (`LumaSample`), brightness, and `sharpness(of:)`. |
| `Sources/FrameInterpolator.swift` | `FrameInterpolator`: wraps `VTFrameProcessor` and produces the in-between frame. |
| `Sources/Renderer.swift` | `Renderer`: the Metal pipeline with YCbCr to RGB conversion, the MetalFX upscaler and the final copy into the drawable. |
| Diagnostics and window files | Per-second counters, the log line and command file; the window, key handling, info panel, display link setup and the capture and delivery queues. These are split out of the former single-file app. |
| `Sources/Info.plist` | Bundle metadata: minimum macOS 26, camera and microphone usage strings, `LSSupportsGameMode`. |

`Cadence` and `Reserve` have no dependencies on AppKit or AVFoundation, which is why `./test.sh` can compile them on their own and run all 34 checks, most of them against real recordings. `BorderRepair` only needs CoreVideo and is tested the same way.

## Threads and queues

Three stages run on three separate execution contexts. They are decoupled on purpose.

| Stage | Context | Job |
| --- | --- | --- |
| Capture | Serial queue, user-interactive QoS | Receives each frame from AVFoundation, samples it, runs `Cadence`, and decides how many frames to generate. Does no interpolation. |
| Delivery | Serial queue, user-interactive QoS | Generates the in-between frames and appends them, with the real frame, to the display queue. |
| Display | Dedicated thread with its own run loop | Runs the display link and draws exactly one image per screen refresh. |

Two smaller queues exist: one loads the interpolation model (it takes more than a second, during which frames pass through ungenerated) and one writes the diagnostics log.

### Why interpolation must not run on the capture queue

The capture queue is the one AVFoundation delivers frames on. `alwaysDiscardsLateVideoFrames` is on, so if the delegate callback is still busy when the next frame arrives, the system silently throws the new frame away. Generation takes 11.5 to 12.5 ms per frame, and a frame period at 60 Hz is 16.7 ms. A callback that also interpolates leaves almost no slack, and any jitter makes the system discard real frames. This was observed directly in an earlier version that interpolated on the capture queue.

The capture queue therefore only classifies and then hands the frame to the delivery queue. If more than two frames are already waiting there, generation is skipped for the new one, and the real frame goes through alone. A skipped generation shows up in the diagnostics as an event.

### Why the display link has its own thread

Window work on the main thread, such as refreshing the info panel once per second, delayed drawing and made the screen skip a frame. The display link therefore runs on a dedicated thread. A port is added to its run loop so the loop stays alive in the instant when one display link is invalidated and the next one has not yet been installed (key D switches draw path).

### The display queue

The display queue holds images waiting for the screen. The display link pulls one image per refresh. When the queue is empty, the previous image is drawn again: leaving a refresh without any drawing hands the decision of what to show to the system, and on a TV that can appear as a flash. The queue is capped at 6 images so it cannot grow while the window is hidden and nothing is pulling.

A game frame enters the queue together with its generated frames, for example `[generated, real]`. When two are generated, the first one enters the queue as soon as it is ready, because the screen needs it before the others.

### Draw paths

Key D toggles between two ways of synchronising with the display:

| Path | Mechanism |
| --- | --- |
| Metal (default) | `CAMetalDisplayLink` with `preferredFrameLatency = 1`: the system hands over a drawable on every refresh, with a scheduled presentation time. |
| Simple | `CADisplayLink` plus `nextDrawable()`: the app is told about the refresh, fetches a drawable and presents immediately. |

The measured draw-to-screen delay of each path, and the gap between them that is still unexplained, are in [MEASUREMENTS.md](MEASUREMENTS.md#draw-path-comparison).

## Measuring change between frames

Every classification decision starts from one number per frame: how much it differs from the previous one.

1. The luma plane of the frame is sampled on an 8-pixel grid, starting at (4, 4). At 1920x1080 that is 240 x 135 = 32,400 points.
2. The sample is compared with the previous frame's sample. The **strength of change** (`force` in the code) is the sum of squared brightness differences over all points.
3. **Motion** is the square root of that strength. Because there are 32,400 points, motion is roughly 180 times the root-mean-square brightness difference. The cadence thresholds below work on strength, the fast-motion limit and the calm limit are quoted as motion, and each section says which it uses.

The mean absolute difference is also kept. A mean absolute difference of 50 levels or more means a scene cut or a flash, and no generation is attempted across it.

The diagnostics log records the motion of every frame, and the files in `Tests/data/` are such recordings, one integer per line.

## Cadence detection

`Cadence.read(_:)` takes the strength of change of each new frame and returns a reading with three fields: whether the game runs at 30 fps, whether this frame is new, and how many generated frames fit before it.

### Noise floor

A copy is never identical to its original: the card adds noise that changes from scene to scene but is almost the same between neighbouring copies. That level is the **floor**.

- The last 24 strengths are kept (`noiseFloorWindow`, 0.4 s, in which a 30 fps game sends 12 copies).
- The floor is the 25th percentile of that window. At 30 fps half the window consists of copies, so the 25th percentile always lands inside them, even when an exact repeat from the card sits among them.
- No conclusion is drawn before 12 frames have arrived (`minimumFrames`). Until then every frame passes through as new.

### New frame or copy

A frame counts as new when its strength is above `floor * 1.3 + 50` (`noiseMargin` = 1.3, `exactRepeatThreshold` = 50). The additive 50 keeps the test sane when the floor is close to zero.

One extra rule handles a game that runs a beat early. Two new frames then arrive back to back, and the second carries about the same motion as the first (measured 0.97 to 1.03 times). If a frame follows a new frame and carries less than 0.6 of its strength (`backToBackMotionRatio`), it is a copy with unusually high noise and is not treated as a game frame. Treating it as new would put two extra images on screen.

### Is it a 30 fps game?

Over the last 16 frames (`alternationWindow`), the sequence of "above floor" flags must alternate: new, copy, new, copy. The number of flips must be at least `count - 1 - acceptedBreaks`, with `acceptedBreaks` = 4. Four breaks keep generation on while the game drops to about 24 fps. Raising it to 5 or 6 switches generation on at lower rates but yields fewer distinct images per second, so it stays at 4.

Things that must not be mistaken for 30 fps, and why they are not:

| Signal | Why it fails the alternation test |
| --- | --- |
| Menu running at 60 fps | Every frame is new. No alternation. |
| Static screen | Every frame is a copy. No alternation. |
| Animation starting or stopping | Blocks of new frames and blocks of copies. Very few flips. |
| Irregular motion at 60 fps | Alternates occasionally, but see the next check. |

The last check is on the copies themselves. The copies in the window must have similar strength: the strongest copy may be at most 1.5 times the weakest (`duplicateSpread`, "duplicate similarity 1.5x"). True copies sit tightly on the floor, while the weak frames of irregular 60 fps motion are spread widely. Exact repeats (strength below 50) are excluded from this comparison, since they carry no information about the noise level. In the recordings used for tuning, neighbouring copies differ by up to 1.4 times, which is why the limit is 1.5.

The floor is always measured inside the same short window, never against the motion of older frames, so a frame with small but real motion is not discarded just because it is small compared with what came before. An earlier classifier took 743 frames of a console menu for a 30 fps game and hid real frames, freezing the picture 43 times for up to 283 ms. The regression tests keep that case covered.

## How many frames are generated

At 30 fps the normal case is **one generated frame per game frame**, at the midpoint, because two screen refreshes separate consecutive game frames and one generated frame fills the gap between them.

`Cadence.generatedFrameCount(interval:hadExactRepeat:)` receives the number of display refreshes since the previous new frame (`interval`) and whether a bit-identical repeat from the card occurred in that span.

| Interval (refreshes) | Exact repeat seen | Generated frames | Reason |
| --- | --- | --- | --- |
| 2 | n/a | 1 | Normal 30 fps. |
| 3 | Yes | 1 | The card repeated a frame. The game did not slow down, and the card soon compensates by skipping a copy. The reserve covers the difference. |
| 3 | No | 2 | The game itself dropped below 30 fps. Three refreshes need filling, and with one generated frame the screen would repeat an image on every late frame. |
| Other, up to 5 | n/a | 1 | Treated as the normal case. |
| More than 5 | n/a | 0 | A stall, not a cadence. Nothing is generated. |

The distinction matters because the card is the usual cause of a late frame, not the game. The card repeats an identical frame and then, shortly after, skips a copy to catch up. Game motion per frame stays unchanged (0.97 to 1.03 times) around these events. Two generated frames would slow the motion for no reason, so a late frame caused by the card gets one.

### Phases for two generated frames

When two are generated, the first is the midpoint between the previous real frame and the current one (phase 0.5). The second is the midpoint between the first generated frame and the current one, which is phase 0.75. The picture then advances in steps of one half, one quarter and one quarter of the game's motion.

Perfectly equal thirds would be better, but Apple's interpolator is fast only at the midpoint. The measurements are 11.5 to 12.5 ms for phase 0.5, twice that for quarters, three times for thirds and eighths. Equal steps over an interval of 3 do not fit in the time budget. Delaying the picture by one game frame and resampling everything to equal steps is possible in principle and is on the roadmap.

### Where generation is suppressed

Generation is suppressed (the real frame goes through alone) when any of these holds:

- The game is not detected at 30 fps, or generation is switched off with G.
- The frame is a copy: nothing new to show, so the frame is dropped.
- A scene cut: the mean brightness change is 50 or more, and a blend would be meaningless.
- Motion above the fast-motion limit (below).
- The interval since the last new frame exceeds 5 refreshes.
- More than two frames are queued for delivery.
- The generator is still loading, or the previous real frame has a different size.

A generated frame is also discarded after the fact if its mean brightness is below 0.6 of the darker of the two real frames, because that would appear as a black flash. An optional sharpness gate exists, but it is set to zero: generated frames come out at 0.5 to 0.8 of the real sharpness regardless of motion, since the generator removes the card's noise, so sharpness cannot separate a blurred frame from a normal one.

## Reserve and refill

### Why a reserve exists

The display pulls one image per refresh. If a game frame arrives one refresh late, which the card causes when it repeats a frame, the queue has nothing to give and the screen repeats an image. The **reserve** is one spare image kept in the display queue at all times. It absorbs a one-refresh delay at the price of one extra refresh of latency (+16.7 ms). Key S toggles it. It starts **off**, favouring responsiveness over the occasional repeated image (roughly one every 13 s).

### The problem with a fixed reserve

The card repeats a frame every few seconds, but only about 44% of the repeats are compensated later by a skipped copy, and the compensation can take up to 5 s. Without compensation the reserve is used up and not refilled, so the next delay repeats an image on screen. A simulation of 3.8 hours of play gave 10.6 repeated images per minute with a reserve that was never refilled.

### Refill

`Reserve` watches the leftover count in the display queue after each pull:

- Images enter two at a time (generated plus real), so the leftover swings between two neighbouring values. With the reserve healthy it alternates 2 and 1 (mean 1.5). With the reserve gone it alternates 1 and 0 (mean 0.5). With one image too many it alternates 3 and 2 (mean 2.5). When the reserve is off, the expected mean is 0.5.
- The mean over a window of 30 pulls (`window`, half a second) separates these cases even when images land right at the pull time.
- A mean more than 0.75 below the expected value flags a **shortage**.
- On the next suitable game frame that would otherwise receive one generated frame, the delivery queue asks `Reserve.requestExtraFrame(motion:)`. If it returns true, that frame gets two generated frames instead of one. Game motion slows for about 50 ms, and the reserve is back without any repeated image.
- After a request, `Reserve` ignores the next 4 pulls (`requestSettleRefreshes`), while the extra frame travels to the queue, and the next request needs a fresh evaluation.

The refill is only granted on a **calm** frame (motion below 900, about five brightness levels of typical difference; `Reserve.calmMotion` stores it squared, `900 * 900`, because it is compared against the change strength, just as `motionLimit` is squared before its comparison). The extra frame is generated from another generated frame, and under strong motion such as a camera turn it comes out smeared. Half of all game frames are calm, and after a shortage a calm frame shows up within 1.7 s in 75% of cases.

Excess is trimmed: a mean more than 1.75 above expected, or a mean more than 0.75 above expected for 20 consecutive windows (`windowsBeforeTrim`, 10 s), removes one image from the queue, because every extra image is 17 ms of latency. Waiting 10 s lets the next card repeat use the spare image first. Trimming after 3 s threw away 2.7 images per minute.

Key E toggles the refill, so its effect can be compared with it off.

Measured effect, with S and E on: see [Reserve and refill results](MEASUREMENTS.md#reserve-and-refill-results).

## Fast-motion cutoff

`motionLimit` is 12000. A new frame whose motion exceeds it is passed through with no generated frame, and the event is counted as "too fast to generate".

The reason is the generator, not the game. Apple's interpolator has no motion vectors from the game and estimates motion from the two images. When the camera whips around, displacement between frames exceeds what it can follow, and it returns a washed-out smear. The screen is better off repeating the previous image for one refresh than showing the smear.

The limit was 8000 at first. On average that excluded few frames, but they come together: in a fast third-person turn motion runs from 8000 to 9400, so most frames of the turn had no generated frame and the turn played at 30 fps. Much of what looked like smear at those speeds was the green tint on the edges, which is now corrected (see [Border repair](#border-repair)), and generated frames at 8000 to 11000 came out at 0.67 to 0.92 of the real sharpness. Hence 12000.

| Limit | Frames left without a generated frame |
| --- | --- |
| 12000 | Only full-screen transitions and the very fastest turns |
| 8000 | About 0.5% (about 8 per minute), most frames of a fast turn |
| 7000 | 1.2% |
| 6000 | 2.8% |

The limit can be changed on the fly with `motion=N` in the command file (see [Diagnostics](#diagnostics)). The refill uses a much stricter limit (motion 900, stored squared in `Reserve.calmMotion`), because the extra frame is built from a generated frame.

## Border repair

In a camera turn, part of the picture near an edge exists in only one of the two real frames: it is entering or leaving the screen. There the generator mixes in samples from outside the picture, which it reads as zero chroma. The result is a green tint in strips along the edges, mostly top and bottom, while luma comes out right.

`BorderRepair` (`Sources/BorderRepair.swift`) corrects the chroma of each generated frame in place:

- It only looks at a band of 96 pixels along each edge, and only when motion is 2000 or more. Below that the strips are a pixel or two deep.
- Green is the colour with the lowest sum of the two chroma components. For each 8x8-pixel block, the two real frames are searched 64 pixels around the same place for their greenest block.
- A block of the generated frame with 3 or more samples greener than that (by more than 10 levels) is faulty. It and its neighbours take the chroma the two real frames have at the same place. Chroma has little detail, so over the generated luma this passes unnoticed.

It never invents colour: real content always exists nearby in one of the real frames, so real green, such as a lawn, is left alone. Where the fault lies over real green, part of it stays. The correction costs about 2 ms per generated frame and runs on the delivery queue, right after generation. The log counts the corrected blocks per second.

## Frame generation

`VTLowLatencyFrameInterpolationConfiguration` is created for the frame size with `numberOfInterpolatedFrames = 1`, and each request uses `interpolationPhase = [0.5]`. The session loads once per frame size, which takes more than a second, and frames pass through ungenerated until it is ready.

The processor accepts only 8-bit 4:2:0. The capture output therefore requests `420YpCbCr8BiPlanarVideoRange` from AVFoundation, which converts from the card's `yuvs` (8-bit 4:2:2) in the system, so there is no choice here. The conversion is part of the 19 to 20 ms USB and conversion stage. Asking the card itself for `420v` is a different matter and a bad idea: the picture flashes, generation switches on and off, and it runs 50% slower (see [MEASUREMENTS.md](MEASUREMENTS.md)).

Each request waits at most 50 ms. If the generator is late, the real frame is shown instead of stalling the picture. After a successful generation the colour attachments of the real frame are copied to the generated one, so it does not come out in a different tone.

The Apple interpolator's limits on this hardware (1080p ceiling, no 3-frame mode at 120 Hz, no upscaling interpolation above 640 points) are listed in [MEASUREMENTS.md](MEASUREMENTS.md#apple-interpolation-limits-on-the-m4).

## Drawing, colour and MetalFX

The renderer in the Metal pipeline works on the two planes of the capture buffer directly.

1. **Conversion.** A fragment shader reads the luma plane (`r8Unorm`) and the chroma plane (`rg8Unorm`) as textures and converts from video-range BT.709 to RGB: it removes the 16 to 235 and 16 to 240 offsets and scales to full range, then applies the BT.709 matrix (1.5748, 0.1873, 0.4681, 1.8556).
2. **Shadows.** The result is raised to an exponent (default 1.0). Keys `[` and `]` change it between 1.2 and 0.5 in steps of 0.05, which lifts dark areas without clipping the highlights. Key 0 resets it.
3. **Colour space.** The drawing layer is tagged **sRGB**, not BT.709. A console game is mastered for an ordinary sRGB display, and tagging the layer as BT.709 video made macOS crush the shadows (a tone of 14 out of 255 became 3 and disappeared into black).
4. **MetalFX.** If the drawable has more pixels than the video, in both dimensions, the converted frame is rendered into a texture at video size and upscaled with `MTLFXSpatialScaler` (perceptual colour mode). Otherwise the picture is drawn straight into the drawable. Key R toggles MetalFX, so the upscale can be compared with plain stretching.
5. **Copy.** The upscaled texture reaches the drawable through a render pass with nearest sampling, not through a blit, since a blit would need a drawable that is readable and writable, which is outside the system's default.
6. **Layout.** The layer takes the largest 16:9 rectangle that fits the window, and the rest stays black.

The app also opens on an external display when one is attached, goes full screen, keeps the display from sleeping, and declares the work as user-initiated and latency-critical.

## Diagnostics

Start the app with a log file to turn the info panel on and record one line per second:

```sh
open build.noindex/FrameGen.app --args --diagnostics /tmp/frames.txt
```

A line holds, in order, the card mode, then these groups. The exact labels are those printed by the app.

| Group | Content |
| --- | --- |
| Counts | Frames arrived, new, generated, shown, failed, repeated by the card, refreshes with no new image ("empty"), images dropped from the queue, extra frames generated for the refill. |
| Settings | State of generation, reserve, refill, MetalFX and sound, so each line says which settings it was measured under. |
| Queue | Average leftover images per pull. |
| Draw path | `metal` or `simple`. |
| Delays (ms) | Capture (system timestamp to the app), queue (arrival to draw), draw-to-screen, arrival-to-screen with the worst case. |
| Sharpness | Histogram of generated-frame sharpness relative to the real frames (below 0.3, then steps of 0.1 up to 0.9 and above), the worst one with its motion, the gate limit, and the blurred count. |
| Fast motion | Frames left without a generated frame, and the current limit. |
| Border repair | Blocks of the generated frames whose colour was corrected (see [Border repair](#border-repair)). |
| Out of step | Images shown glued to the previous one, and images shown after a hole in the refresh sequence. Both stay at zero when drawing is on time. |
| Generation | Mean generation time per frame. |
| Image | How the frame is drawn, for example "1920x1080 upscaled to 3840x2160 with MetalFX". |
| Brightness levels | Minimum, maximum and low-level histogram of the last frame. |
| Events | See below. |
| Rhythm | One character per frame: `N` new, `.` copy, `-` not a 30 fps game. |
| Changes | Motion of every frame in the second, comma-separated. |

Events that can appear in a line:

| Event | Meaning |
| --- | --- |
| Card skipped N ms | The card's timestamps jumped by more than 25 ms: it stopped sending. |
| Capture delayed N ms | Timestamps are fine but delivery to the app lagged by more than 42 ms: the Mac was slow. |
| Card sent N dark frames | A dark flash that came from the card itself. A drop that does not recover within 3 frames is a cut to a dark scene and is not logged. |
| Capture dropped a frame | AVFoundation discarded a frame because the previous one was still being handled. |
| Generation took N ms | More than 25 ms per generated frame. |
| Generation skipped | More than two frames were waiting for delivery. |
| Generated frame dark | The generator returned a frame under 0.6 of the real brightness, and it was kept off screen. |
| Display stalled N ms | More than 42 ms between display refreshes. |
| Display reconfigured by the system | The OS lost and found the display again (cable, adapter, hub). A black flash may come from here. |
| Window hidden, window visible again | Occlusion state changes. |

### Command file

With `--diagnostics <file>`, once per second the app looks for `<file>.command`. If it exists, the app reads it, deletes it, and executes each whitespace-separated word:

| Word | Effect |
| --- | --- |
| A key letter such as `s`, `e`, `g`, `r`, `i`, `m` | Same as pressing the key. |
| `draw=N` | Select the draw path: `0` Metal, `1` simple. |
| `sharpness=0.6` | Set the sharpness gate: generated frames below that fraction of the real sharpness are not shown. |
| `dump` | With `--dump-frames`, start another round of saved frames. |
| `motion=7000` | Set the fast-motion limit. |

```sh
echo "s e motion=7000" > /tmp/frames.txt.command
```

This allows settings to be compared during a live session without relaunching the app (every relaunch blanks the picture) and without touching the keyboard. Because settings can also be changed by hand, check the settings group in each line when comparing runs.

## Tests

`./test.sh` compiles `Sources/Cadence.swift`, `Sources/Reserve.swift` and `Tests/main.swift` and `Sources/BorderRepair.swift` on their own and runs 34 checks. The inputs are four real recordings from the capture card in `Tests/data/` and synthetic series. Each recording line is the motion of one frame.

| File | Content |
| --- | --- |
| `menu-60fps.txt` | One minute of console menu at 60 fps, with animations that start and stop. |
| `game-30fps.txt` | Two minutes of 30 fps gameplay: busy scenes, almost still scenes, cuts and a loading screen. |
| `game-slow.txt` | Two minutes of a heavy section at about 27 fps with no card repeats. |
| `game-card-repeats.txt` | Three minutes of 30 fps gameplay in which the card repeated 26 frames, half of them never compensated. |

The checks cover classification (no real frame hidden, no menu frame mistaken for a game), the number of generated frames, images delivered per refresh, and a simulation of the display queue with and without the refill.
