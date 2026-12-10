# Hardware

This document describes the setup FrameGen was developed and measured on, recommendations for reproducing it, and troubleshooting notes. Other hardware may work, but only this combination has been tested.

## Tested setup

| Part | Detail |
| --- | --- |
| Computer | MacBook Air M4, fanless, internal display at 60 Hz |
| Operating system | macOS 27.3 (the app targets macOS 26 and later) |
| Capture card | MacroSilicon MS2131, shown by macOS as "USB3 Video" (vendor `0x345f`, product `0x2131`) |
| Card connection | USB 3.0 at 5 Gb/s |
| Card mode | 1920x1080 at 60 fps, pixel format `yuvs` (8-bit 4:2:2, uncompressed) |
| Console | PS5 playing GTA VI at 30 fps |
| Console output | 3840x2160 at 60 Hz, HDR off |
| TV | LG (2018 model), connected to the Mac through a USB-C hub at 3840x2160 at 60 Hz |
| Mac to TV | YCbCr, 8-bit, limited range |

How the parts connect:

```text
PS5 --HDMI--> capture card --USB 3--> Mac --USB-C hub--> TV
```

Notes on the choices:

- **The card runs 1080p at 60 fps on purpose.** At 4K the card delivers only 18 fps. 1080p is also the largest frame size Apple's interpolator accepts on this Mac. The console may output 2160p; the card scales the signal down, and a 4K input adds no delay.
- **`yuvs` is preferred** over the other formats the card offers. The app ranks modes by frame rate first, then by 16:9 resolution, then by uncompressed over compressed, and then by `yuvs`. Run `build.noindex/FrameGen.app/Contents/MacOS/FrameGen --list` to see the modes the card reports and which one is chosen.
- **HDR must be off on the console.** The card is 8-bit. HDR cannot work through it.
- **The first USB-C hub used with the TV supported only 30 Hz at 4K.** A second hub delivers 3840x2160 at 60 Hz, with the interface at 1920x1080 points. A 30 Hz output halves the rate at which the Mac can show images, so check the refresh rate if the picture looks like 30 fps despite generation being on.
- **Measurements were taken with the TV mirroring the Mac's display.** Extended mode is untested and may change the draw-to-screen delay.

## Recommendations

| Topic | Recommendation |
| --- | --- |
| Capture card port | Use a USB 3 port, directly on the Mac if possible. The card needs 5 Gb/s for 1080p60 uncompressed. A USB 2 port cannot carry the stream. |
| TV input | Set the input the Mac is connected to to **Game mode**. Outside Game mode the TV can add tens of milliseconds. A picture mode such as "Vivid" can add delay, so check it first if the response feels slow. |
| HDR | Turn it off on the console. The card is 8-bit, and the signal chain is SDR. |
| Console output | 2160p60 is fine and verified. 1080p60 should also work. |
| Headphones | Avoid Bluetooth headphones. The app plays the card's audio on the Mac's default output as soon as it arrives, and it does not delay the sound to match the picture. Bluetooth adds its own delay on top. Use wired headphones or the TV's speakers. |
| Fan-less cooling | Nothing needed. 3.5 hours of play showed no throttling. |
| Other software | Close anything that uses the card (OBS, QuickTime, a browser tab). Only one app can open it. Keep other interpolation work off the machine while playing: a second interpolation process raises generation time from about 12 ms to 17 ms or more. |
| Window | Keep the FrameGen window visible and in front. Hiding it stops the display queue from being drained, and the draw path may settle at a higher delay afterwards. |
| Relaunching | Avoid reopening the app while playing. Each launch blanks the picture. |

### Why audio is not delayed

The sound is played through `AVCaptureAudioPreviewOutput` with no deliberate delay, while the picture goes through generation, the display queue and drawing. By calculation the picture trails the sound by roughly 50 ms plus whatever the TV adds. This has not been measured, so audio delay matching is on the roadmap. If it is bothersome, start with a wired output.

## The display mirroring and 30 Hz fix

If the TV starts mirroring the Mac's display again, or falls back to 30 Hz, the display configuration can be repaired with CoreGraphics. It needs **two passes**: changing the mode in the same transaction that ends mirroring does not take effect.

```swift
import CoreGraphics

func configure(_ body: (CGDisplayConfigRef) -> Void) {
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success, let config else { return }
    body(config)
    CGCompleteDisplayConfiguration(config, .forSession)
}

func fixTV(_ tv: CGDirectDisplayID) {
    // Pass 1: leave mirroring.
    configure { CGConfigureDisplayMirrorOfDisplay($0, tv, kCGNullDirectDisplay) }

    // Pass 2: choose the 3840x2160 pixel, 1920x1080 point, 60 Hz mode.
    let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    let modes = CGDisplayCopyAllDisplayModes(tv, options) as? [CGDisplayMode] ?? []
    guard let target = modes.first(where: {
        $0.pixelWidth == 3840 && $0.pixelHeight == 2160
            && $0.width == 1920 && $0.height == 1080 && $0.refreshRate == 60
    }) else { return }
    configure { CGConfigureDisplayWithDisplayMode($0, tv, target, nil) }
}
```

Find the TV's `CGDirectDisplayID` with `CGGetOnlineDisplayList` and `CGDisplayIsBuiltin` (the TV is the display for which it returns 0).

This changes the user's display arrangement. The app does not do it by itself. Doing it by hand in System Settings, Displays, gives the same result.

## Troubleshooting

Run the app with `--diagnostics <file>` to get a one-line-per-second log (see [ARCHITECTURE.md](ARCHITECTURE.md#diagnostics)). Most items below have an event that tells you where the problem is.

### Black flashes

| Item | Detail |
| --- | --- |
| Symptom | A short black flash, sporadic. |
| Status | Cause not confirmed. |
| What was observed | The system log showed signal failure warnings from the TV link at two moments, with the hub running at 8.1 Gb/s on two lanes. No dark frame passed through the app during 400 s of watching. |
| First checks | Look in the diagnostics for "Card sent N dark frames" (the flash comes from the card) and "Display reconfigured by the system" (the OS lost and found the display). If neither appears, the flash is downstream of the app: the hub, cable or TV. |
| Things to try | A different USB-C hub or cable that is rated for 4K60. A TV mode with a lower link rate, such as 1080p. Switching the TV mode blanks the TV for a few seconds, so do it when you are not playing. |
| If it comes back | Note the time, then cross-check with the diagnostics and with the `EventLog` entries from `ioreg`. |

### Half-second stalls

| Item | Detail |
| --- | --- |
| Symptom | The image freezes for around half a second. |
| Status | Rare (one in 215 s once, two at start-up another time). No cause found. |
| Check | The events "Display stalled N ms", "Card skipped N ms", "Capture delayed N ms" and "Capture dropped a frame". They say whether the stall was in the card, in the Mac or in drawing. |

### Washed-out colours

| Item | Detail |
| --- | --- |
| Symptom | Colours look pale, or blacks look grey. |
| Status | No fault was found on the Mac path. The sRGB colour handling, the BT.709 conversion and the range conversion were checked. The TV settings are the main suspect. |
| Black looks grey | The TV's black level or HDMI range does not match the limited-range YCbCr that the Mac outputs. If the TV has a black level or HDMI range option, set it to match the limited-range output (often called Low or Auto). |
| Black is fine, saturation is weak | The picture mode or colour gamut. Try a neutral or game picture mode and check the colour gamut setting. Avoid Vivid, which also tends to add delay. |
| Dark scenes lack detail | Press `]` to lift the shadows. Press `[` to darken them, and `0` to reset. |

### The picture repeats an image every few seconds

The capture card repeats a frame and later skips one. A reserve absorbs this at the price of one extra frame of delay. Press S to turn the reserve on, and leave E (refill) on. See [MEASUREMENTS.md](MEASUREMENTS.md#reserve-and-refill-results).

### Smeared or washed-out frames in fast camera turns

The green tint on the picture's edges in camera turns is corrected by the app. If turns still look smeared, lower the motion limit with `motion=8000` through the command file: frames above it are not generated, at the price of the turn playing at 30 fps. To see what the generator produced, start the app with `--dump-frames <directory>`: it saves the real and generated frames of fast motion as JPEG. Some artefacts, such as a jagged edge along a wall, come from Apple's interpolator and cannot be fixed.

### The picture looks like 30 fps

Check, in order: generation is on (G), the info panel (I) shows a non-zero count of generated frames per second, the game is detected (rhythm `N.N.` in the diagnostics), the game is not above the fast-motion limit, and the TV is at 60 Hz (see the fix above).

### Another app has the card

If the picture does not open, close OBS, QuickTime Player and any browser tab using the card, then reconnect it.

### The camera and microphone permission is requested again

The permission is tied to the app's signature. Builds signed with an Apple Development identity keep it between builds. An ad-hoc signature changes every build, and macOS asks again. See `./build.sh` and the `SIGN_IDENTITY` variable in the [README](../README.md).

### The TV adds a lot of delay

Check that the input is in Game mode. Outside it, the TV's own processing, including its motion interpolation, adds a large delay (an LG TV was measured at 86 ms by a third party outside Game mode).
