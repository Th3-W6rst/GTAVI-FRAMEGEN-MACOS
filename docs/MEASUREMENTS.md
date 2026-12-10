# Measurements

Every number below was measured on the tested setup described in [HARDWARE.md](HARDWARE.md): a MacBook Air M4 (fanless), a MacroSilicon MS2131 capture card at 1920x1080 60 fps, a PS5 running GTA VI at 30 fps, and a 4K60 TV mirroring the Mac. The delay figures come from the app's own diagnostics (see [ARCHITECTURE.md](ARCHITECTURE.md#diagnostics)), so each can be reproduced. Where a number was not measured end to end, the text says so.

## Contents

- [Latency budget](#latency-budget)
- [USB stage](#usb-stage)
- [Capture card latency](#capture-card-latency)
- [End-to-end estimate](#end-to-end-estimate)
- [Draw path comparison](#draw-path-comparison)
- [Apple interpolation limits on the M4](#apple-interpolation-limits-on-the-m4)
- [Thermal test](#thermal-test)
- [Capture card repeat behaviour](#capture-card-repeat-behaviour)
- [Reserve and refill results](#reserve-and-refill-results)
- [Heavy game sections](#heavy-game-sections)
- [Generated frame quality](#generated-frame-quality)
- [Discarded with measurements](#discarded-with-measurements)
- [Test recordings](#test-recordings)
- [Prior art](#prior-art)

## Latency budget

Measured from the moment a frame arrives in the app to the moment the system reports it on screen, with the TV mirroring the Mac at 4K60.

| Stage | Reserve off | Reserve on | Notes |
| --- | --- | --- | --- |
| Generation | 12.5 ms | 12.5 ms | One interpolated frame at phase 0.5. |
| Real frame waits behind the generated one | 16.7 ms | 16.7 ms | The generated frame occupies the refresh before the real one. |
| Reserve | 0 ms | 16.7 ms | One spare image in the display queue. |
| Wait for the next display refresh | About 12 ms | About 12 ms | Average wait for the next display refresh. |
| **Queue subtotal (arrival to draw)** | **44 ms** | **58 ms** | The components sum to roughly 41 and 58 ms. The measured value for the reserve-off case is 44. |
| Draw to screen | 49 ms | 49 ms | Three refreshes, fixed, on the Metal draw path. |
| **Arrival to screen** | **93 ms** | **108 ms** | |

Two things follow from the table. First, the reserve costs exactly one refresh, and its only benefit is avoiding a repeated image when the card hiccups. Second, the largest single item is draw to screen (49 ms), which is the biggest remaining target. The simple draw path reached 33 ms for a while, which is why that item is on the roadmap.

## USB stage

| Measurement | Value |
| --- | --- |
| System timestamp to arrival in the app (USB transfer and format conversion) | 19 to 20 ms on average |
| Spread | Sawtooth between 12 and 26 ms |

This stage is the time a frame spends between the operating system stamping it and the app's callback receiving it. It excludes whatever happens inside the card before the stamp. It is reported as `capture` in the diagnostics.

## Capture card latency

The MS2131 was measured in a separate project using the same chip.

| Measurement | Value |
| --- | --- |
| HDMI signal to arrival in the app, original firmware | 41.6 ms on average |
| Same, third-party firmware | About 21 ms |
| Effect of a 4K input signal | None added |
| Repeated frames from a 59.94 Hz source | 5.7 to 14.7 per minute expected; 9 to 12.6 measured |

The 41.6 ms figure already contains the 19 to 20 ms USB stage above, so the two must not be added.

## End-to-end estimate

| Part | Value |
| --- | --- |
| HDMI in to arrival in the app (card) | About 42 ms |
| Arrival to screen, reserve off | 93 ms |
| **Total, reserve off** | **About 135 ms** |
| **Total, reserve on** | **About 150 ms** |
| Added by the TV | Not measured. Depends on picture mode; use Game mode. |

The total is a sum of independent measurements and has never been confirmed with a camera. Measuring it with a 240 fps phone camera filming the controller and the screen is on the roadmap.

## Draw path comparison

Measured with the TV mirrored. Key D toggles between the two paths.

| Path | Draw to screen | Out-of-step images | Comment |
| --- | --- | --- | --- |
| Metal (`CAMetalDisplayLink`) | 49 ms | None | Steady. |
| Simple (`CADisplayLink` plus `nextDrawable`) | 33 ms for the first 17 s | None | After the window was hidden and shown again it settled at 50 ms and never returned to 33. Not explained. Suspected cause: window compositing versus direct scan-out. The window server sits at about 20% CPU throughout. |

## Apple interpolation limits on the M4

These are the limits of `VTLowLatencyFrameInterpolation` and its neighbours on this machine, measured by trying each configuration. They shaped the whole design.

| Question | Result |
| --- | --- |
| Largest supported frame size | 1080p. |
| Time for one interpolated frame (phase 0.5) | 11.5 to 12.5 ms. |
| Three interpolated frames (a 120 Hz target) | 34 ms. Does not fit in a 16.7 ms frame period. |
| Quarter phase (0.25, 0.75) | Twice the cost of the midpoint. |
| Thirds and eighths | Three times the cost. Equal steps over an interval of 3 therefore do not fit in time. |
| Interpolation combined with 2x upscaling | Only up to 640 points of input. |
| AI super-resolution | Rejects 1080p input. |
| Pixel format | 8-bit 4:2:0 only. |

Running another interpolation process next to the app raises the app's generation time from 12 ms to 17 ms or more. Measurements therefore have to be made with nothing else interpolating.

## Thermal test

| Measurement | Value |
| --- | --- |
| Duration | 3.5 hours of continuous play |
| Generation time at start and at end | 12.4 ms in both cases |
| Thermal warnings | None |
| Cooling | None needed (fanless MacBook Air) |

Heat is not a constraint. An earlier session saw generation take 16.2 ms during an afternoon and did not reproduce it. Builds and measurements were running at the same time, which may explain it, and no cause was identified.

## Capture card repeat behaviour

The capture card sometimes repeats a frame bit-for-bit and then, shortly after, skips a copy to catch up. This is what makes the picture stutter, not the game.

| Property | Value |
| --- | --- |
| Pattern | Repeat, then skip, in that order |
| Rate | 0.2 to 2.2 per second depending on the moment. An evening average was one repeat every 7.5 s (0.15 per second). |
| Share later compensated | 44%. The compensation takes up to 5 s. |
| Game motion per frame around these events | Unchanged (0.97 to 1.03 times) |

Because the game itself did not slow down, a late frame caused by the card gets one generated frame, not two. Two are reserved for the case where the game drops below 30 fps.

## Reserve and refill results

| Measurement | Result |
| --- | --- |
| Live, reserve off (93 ms) | 4.2 to 4.7 repeated images per minute, about one every 13 s. |
| Live, reserve on, refill on | 0 repeated images in 325 s, with the card repeating 12.6 times per minute. |
| Simulation of 3.8 hours, reserve on, refill off | 10.6 repeated images per minute. |
| Simulation of 3.8 hours, reserve on, refill on | 5.1 repeated images per minute. |
| Simulation of one evening | 10.1 repeated images per minute, against 0.17 to 0.2 per second in the real log. The simulation matches the app. |
| Refill granted only on calm frames | Calm frames (motion below 900) are half of all frames. After a shortage, one appears within 1.7 s in 75% of cases. |
| Trimming after 3 s instead of 10 s | Threw away 2.7 images per minute. |

The default is reserve off with refill on, which prefers a faster response to a repeated image every 13 s or so.

## Heavy game sections

| Measurement | Value |
| --- | --- |
| Frame rate in heavy sections | 23 to 29 fps |
| Character | A constant slower rate with the same motion per frame, not hiccups |
| Share of play | About 900 s in 3.5 hours (roughly 7%) |
| Test over 7 minutes | 18 s of slow play |

Two generated frames per game frame in the slow sections, compared with one:

| Game rate | New images per second, one generated | New images per second, two generated |
| --- | --- | --- |
| 27 to 28 fps | 55.4 | 59.0 |
| 25 to 26 fps | 51.7 | 59.8 |

The sample is small (18 s of slow play), so a long session should confirm it. The steps are uneven (half, a quarter and a quarter of the motion) because quarter phases are the only ones that fit in the time.

## Generated frame quality

| Measurement | Value |
| --- | --- |
| Sharpness of generated frames relative to real frames | 0.5 to 0.8, median 0.7 |
| Dependence on motion | Almost none, because the generator removes the card's noise |
| Sharpness gate | Zero (off). It cannot separate a blurred frame from a normal one. |
| Frames excluded from generation at motion limit 8000 (the limit until 2026-12-09) | About 0.5% (8 per minute) on average, but most frames of a fast turn |
| At 7000 | 1.2% |
| At 6000 | 2.8% |
| Frames above 8000 in 147 s measured after the change | 0 |
| Motion in fast third-person camera turns | 8000 to 9400 |
| Sharpness of generated frames at motion 8000 to 11000, limit raised to 12000 | 0.67 to 0.92 (19 frames) |
| Border repair cost | About 2 ms per generated frame at motion 2000 or more (generation 12.7 ms calm, 14.1 ms with it) |

In camera turns the generator tints strips along the picture's edges green, where content exists in only one of the two real frames. Frames saved with `--dump-frames` showed that luma is right there and only chroma is wrong, which `BorderRepair` corrects. With that in place the motion limit went from 8000 to 12000: at 8000 most frames of a fast turn had no generated frame, and the turn played at 30 fps. Some artefacts remain, such as a jagged edge on top of a wall and smear in full-screen transitions, and they are limits of Apple's generator.

## Discarded with measurements

| Idea | Result | Verdict |
| --- | --- | --- |
| Ask the card for `420v` directly | The picture flashes, generation switches on and off (71 of 223 s), and it is 50% slower (19.4 ms against 12.2 ms) | Rejected |
| Present without waiting for the refresh (`displaySyncEnabled` false) | 33 ms draw to screen at times, but 82 images glued to the previous one and 169 holes per minute | Rejected |
| `maximumDrawableCount` 2 instead of 3 | No difference | Rejected |
| `framebufferOnly` true or false | No difference | Rejected |
| MetalFX frame interpolation | Needs motion vectors and depth from the game | Not usable |
| 4K capture | Only 18 fps from the card | Rejected |
| HDR | Impossible: the card is 8-bit. Turn it off on the console. | Not possible |
| Running interpolation on the capture queue | The system throws away frames while the queue is busy | Replaced by the three-queue design |
| Sharpness gate to remove smeared frames | Generated sharpness has no tail that a threshold could separate | Left at zero |
| Trimming the reserve after 3 s | Threw away 2.7 images per minute | Moved to 10 s |
| Raising `acceptedBreaks` to 5 or 6 | Generation starts below 24 fps, but fewer distinct images per second | Left at 4 |

## Test recordings

The four recordings in `Tests/data/` were captured from the card and are used by `./test.sh` (34 checks, 3 of them on synthetic frames for the border repair).

| File | Frames | What it shows |
| --- | --- | --- |
| `menu-60fps.txt` | 3,577 | A minute of console menu at 60 fps with animations that start and stop. An earlier classifier took 743 of these frames for a 30 fps game and froze the picture 43 times, up to 283 ms. |
| `game-30fps.txt` | 7,097 | Two minutes of play with busy scenes, almost still scenes, cuts and a loading screen. The earlier classifier hid real frames 17 times, up to 200 ms. |
| `game-slow.txt` | 7,200 | Two minutes of a heavy section, about 27 fps on average, no card repeats. With one generated frame per game frame, 10% of refreshes repeated an image. |
| `game-card-repeats.txt` | 10,800 | Three minutes in which the card repeated 26 frames, half without compensation. In the app these three minutes had 20 refreshes with a repeated image and 7 dropped images. |

## Prior art

SmoovPlay is an open-source project that brings a PS5 to a PC with RIFE interpolation. It converged on the same structure: repeated frames detected by a threshold learned over 16 frames, scene-cut handling, and waiting one refresh. It measures 20.8 ms from frame arrival to screen at 60 fps, delays the audio so it matches the picture, and measures total delay with a phone filming in 240 fps slow motion. Its mode for games below 30 fps is experimental and adds 17 to 50 ms.

The numbers are not directly comparable: SmoovPlay targets a PC with a different pipeline. FrameGen's 93 ms includes one generated frame, one frame behind it, the refresh wait and three refreshes to the glass. Delaying the audio and measuring with a high-speed camera are both on the FrameGen roadmap.

The TV's own interpolation is an alternative worth comparing once end-to-end delay is measured. RTINGS measured 86 ms on an LG TV outside Game mode.
