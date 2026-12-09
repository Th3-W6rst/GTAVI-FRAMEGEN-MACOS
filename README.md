<div align="center">

# GTAVI-FRAMEGEN-MACOS

### Play 30 fps console games at 60 fps on a Mac.

**FrameGen** takes the picture from a USB capture card, works out which frames the game really drew,<br>
and inserts a generated frame between each pair with Apple's on-device frame interpolator.

[![Tests](https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS/actions/workflows/test.yml/badge.svg)](https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS/actions/workflows/test.yml)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-555)
![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)
![No dependencies](https://img.shields.io/badge/dependencies-none-2ea44f)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

![A 30 fps source next to the 60 fps result](docs/assets/hero-30-vs-60.gif)

<sub>Synthetic test scene from <code>Tools/interpolation-demo</code>, interpolated for real on a MacBook Air M4. Played at half speed so the difference is visible.</sub>

</div>

## At a glance

| | |
| --- | --- |
| **Output** | 60 distinct images per second from a 30 fps game, at 1080p |
| **Interpolator** | `VTLowLatencyFrameInterpolation` (VideoToolbox), about 11.3 ms per frame on an M4 |
| **Delay added** | About 93 ms from frame arrival to light on the screen (measured) |
| **Game support needed** | None: no motion vectors, no depth, no mods. It works from the video signal alone |
| **Code** | Native Swift, no third-party dependencies, built with `swiftc`. No Xcode project |
| **Tested with** | GTA VI on PS5, MacroSilicon MS2131 capture card, MacBook Air M4, macOS 27.3 |

## Why

Many console games run at 30 fps in their graphics mode. A TV can interpolate, but its processing adds a lot of delay unless it is bypassed, and it cannot be tuned. A Mac with an M-series chip has a hardware-accelerated, low-latency interpolator and a fast GPU. FrameGen connects the two.

The hard part is not the interpolation. It is knowing when to interpolate: a 30 fps game arrives as a 60 Hz signal, every frame twice, with a capture card adding noise, repeating frames and skipping copies. FrameGen detects the cadence from the images alone, generates one frame per game frame, and handles the cases where the card or the game hiccups.

## How it works

```text
capture card -> classify (is it new? is it 30 fps?) -> interpolate -> display queue -> one image per refresh
```

![Pipeline](docs/assets/pipeline.svg)

- The capture queue only **classifies** frames. Interpolating there makes the system drop frames.
- A separate delivery queue **interpolates**, and a display link thread **draws exactly one image per refresh**.
- Cadence is detected from the noise floor of the card, not from the game. Menus at 60 fps and still images pass through untouched.
- A **reserve** and a **refill** keep the display queue from running dry when the card repeats a frame.
- Fast camera turns are left alone, because the generator would return a smear.

![A generated frame between two real ones](docs/assets/generated-frame.png)

<sub>The generated frame lands half way: 33.9 dB PSNR against the true middle frame, versus 19.9 dB for repeating the previous frame.</sub>

![Cadence detection on a real recording](docs/assets/cadence.png)

The full explanation, with a flowchart and every threshold, is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). The numbers behind each decision are in [docs/MEASUREMENTS.md](docs/MEASUREMENTS.md).

## Requirements

| Item | Requirement |
| --- | --- |
| Mac | Apple Silicon (tested on a MacBook Air M4). |
| macOS | 26 or later (tested on 27.3). |
| Build tools | Xcode Command Line Tools with the macOS SDK. A full Xcode install is not needed. |
| Capture card | A UVC card that delivers 1080p60 over USB 3. Tested with a MacroSilicon MS2131 ("USB3 Video"). |
| Console or source | Any 30 fps source. Set the console output to SDR (HDR off). |
| Display | A 60 Hz or faster display. |

See [docs/HARDWARE.md](docs/HARDWARE.md) for the tested setup and recommendations.

## Quick start

```sh
git clone https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS.git
cd GTAVI-FRAMEGEN-MACOS

./build.sh                    # Builds and signs build.noindex/FrameGen.app
./build.sh --install          # Same, and copies the app to /Applications
./build.sh --install --no-build   # Installs the already-built app
```

Signing uses the first "Apple Development" identity in your keychain. Set `SIGN_IDENTITY` to choose another one. Without any identity the app is signed ad hoc, and macOS asks for the camera permission again after every build.

1. Connect the console to the capture card and the card to a USB 3 port.
2. Open the app: `open build.noindex/FrameGen.app`.
3. Grant **camera** access (the card appears as a camera) and **microphone** access (the card's audio). The app asks the first time.
4. The picture opens full screen on an external display if one is connected. Press F to switch between window and full screen.
5. Put the TV in Game mode and start the game.

To see which modes the card offers, and which one is chosen:

```sh
build.noindex/FrameGen.app/Contents/MacOS/FrameGen --list
```

### Keys

| Key | Action |
| --- | --- |
| G | Turn frame generation on or off. |
| S | Turn the reserve on or off. The reserve keeps one spare frame in the display queue and adds 16.7 ms. It starts off. |
| E | Turn the reserve refill on or off. |
| D | Switch the draw path between Metal (`CAMetalDisplayLink`) and simple (`CADisplayLink` with `nextDrawable`). |
| R | Turn MetalFX upscaling on or off. |
| F | Toggle full screen. |
| I | Show or hide the info panel. |
| M | Mute or unmute. |
| Up, Down | Raise or lower the volume. |
| ] , [ | Lift or darken the shadows. |
| 0 | Reset the shadows. |
| Q | Quit. |

## Latency

![Latency budget](docs/assets/latency.svg)

## Diagnostics

Start the app with a log file to get one line per second: frames arrived, new, generated and shown, repeats from the card, the delay at each stage, sharpness of the generated frames, and events such as dropped frames or display stalls.

```sh
open build.noindex/FrameGen.app --args --diagnostics /tmp/frames.txt
```

While it runs, the app polls `/tmp/frames.txt.command`. Write key letters, `draw=N`, `sharpness=0.6` or `motion=7000` there to change a setting without relaunching:

```sh
echo "s motion=7000" > /tmp/frames.txt.command
```

The log format and the events are described in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#diagnostics).

## Try the interpolator without a capture card

`Tools/interpolation-demo/run.sh` renders a synthetic 30 fps scene, doubles it to 60 fps with the same VideoToolbox interpolator, and writes the frames as PNG. It needs no hardware.

```sh
Tools/interpolation-demo/run.sh                  # 90 frames into ./interpolation-demo-output
Tools/interpolation-demo/run.sh --video          # Also writes a side-by-side video (needs ffmpeg)
```

## Limitations

FrameGen is honest about what it costs.

| Limitation | Detail |
| --- | --- |
| Latency | About 93 ms from frame arrival to screen with the reserve off (108 ms with it on), plus about 40 ms in the capture card. That makes roughly 135 ms before the TV, an estimate not yet measured end to end. Fine for single-player games, not for competitive play. |
| Softer generated frames | Generated frames have 0.5 to 0.8 of the sharpness of real frames. |
| Fast camera turns | Frames with very fast motion are not generated, because the generator returns a smear. The screen repeats the previous image for that moment. |
| Resolution | 1080p only. It is the largest size Apple's interpolator accepts on an M4, and the card delivers only 18 fps at 4K. |
| SDR only | The card is 8-bit, so HDR cannot work. |
| Audio | The sound is not delayed to match the picture. Wired headphones or the TV speakers are recommended. Bluetooth makes it worse. |
| Heavy game sections | Below 30 fps the picture advances in uneven steps (half, a quarter, a quarter of the motion). |
| Occasional repeated image | With the reserve off, the card's repeated frames cause a repeated image about every 13 s. |

FrameGen works with any 30 fps source, not just GTA VI.

**Not affiliated.** FrameGen is an independent project. It is not affiliated with, endorsed by or sponsored by Rockstar Games, Take-Two Interactive, Sony Interactive Entertainment or Apple. Grand Theft Auto, GTA VI, PlayStation, PS5 and macOS are trademarks of their respective owners, used here only to describe compatibility.

## Roadmap

- Measure the end-to-end delay with a 240 fps phone camera filming the controller and the screen.
- Equal-step resampling for games below 30 fps, by delaying the image one game frame and resampling to equal steps.
- Lower the draw-to-glass delay from 49 ms to 33 ms. The simple draw path reached 33 ms for a while before settling at 50 ms. The cause is not yet known.
- Delay the audio to match the picture.
- Confirm whether `LSSupportsGameMode` activates macOS Game Mode for the app.
- Black flashes and half-second stalls: find the cause (see [docs/HARDWARE.md](docs/HARDWARE.md#troubleshooting)).
- An app icon.

## Contributing

Issues and pull requests are welcome. Useful contributions include measurements on other Macs and capture cards, and recordings of the diagnostics log from games that behave differently.

- Run `./test.sh` before opening a pull request. It compiles `Cadence` and `Reserve` on their own and runs 31 checks against four real recordings in `Tests/data/`.
- Keep `Cadence.swift` and `Reserve.swift` free of AppKit and AVFoundation dependencies, so they stay testable.
- When a change affects delay or classification, include the diagnostics log before and after.
- Update the documentation in the same change as the code.
- The README images are generated: `Tools/readme-assets/build.sh` rebuilds all of them in about 20 s.

## License

MIT. See [LICENSE](LICENSE).
