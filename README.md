<div align="center">

# GTAVI-FRAMEGEN-MACOS

### Play 30 fps console games at 60 fps on a Mac.

**FrameGen** shows a USB capture card full screen and inserts a generated frame between every pair of real ones,<br>with Apple's on-device interpolator. No game support, no mods, no cloud.

[![Tests](https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS/actions/workflows/test.yml/badge.svg)](https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS/actions/workflows/test.yml) ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple) ![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-555) ![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white) ![No dependencies](https://img.shields.io/badge/dependencies-none-2ea44f) [![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

![GTA VI at 30 fps on the left and at 60 fps with FrameGen's generated frames on the right, driving on a highway](docs/assets/hero-30-vs-60.gif)

**60 fps** at 1080p · **~12 ms** per generated frame on an M4 · **93 ms** from frame arrival to screen · **MetalFX** to 4K

[Quick start](#quick-start) · [How it works](#how-it-works) · [Latency](#latency) · [Limitations](#limitations) · [FAQ](#faq) · [Docs](docs/)

</div>

## Quick start

**[Download FrameGen for Mac](https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS/releases/latest)**, unzip it and move **FrameGen.app** to Applications. It is not notarized, so the first time macOS blocks it: open **System Settings → Privacy & Security** and click **Open Anyway**.

Or build it from source, with no security prompt:

```sh
git clone https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS.git
cd GTAVI-FRAMEGEN-MACOS
./build.sh --install          # Builds, signs and copies FrameGen.app to /Applications
```

Connect the console to the capture card and the card to a USB 3 port, then open **FrameGen** and allow camera and microphone access (the card shows up as both). It opens full screen on the external display.

> [!IMPORTANT]
> Set the console to 1080p or 4K at 60 Hz with **HDR off** (the card is 8-bit), and put the TV input in **Game mode**: outside it the TV adds tens of milliseconds of its own.

**Needs:** An Apple Silicon Mac on macOS 26 or later, a UVC capture card that delivers 1080p at 60 fps over USB 3, a 30 fps source over HDMI and a 60 Hz or faster screen (Xcode Command Line Tools only to build from source). Tested on a MacBook Air M4 with a MacroSilicon MS2131 card and GTA VI on a PS5 ([hardware notes](docs/HARDWARE.md)).

<details>
<summary><b>Keys</b></summary>

| Key | Action |
| --- | --- |
| <kbd>G</kbd> | Frame generation on or off. |
| <kbd>S</kbd> | Reserve on or off: one spare frame in the display queue. Smoother when frames run late, but adds 16.7 ms. Starts off. |
| <kbd>E</kbd> | Reserve refill on or off. |
| <kbd>R</kbd> | MetalFX upscaling on or off. |
| <kbd>D</kbd> | Draw path: Metal (`CAMetalDisplayLink`) or simple (`CADisplayLink`). |
| <kbd>F</kbd> · <kbd>I</kbd> · <kbd>M</kbd> | Full screen, info panel, mute. |
| <kbd>↑</kbd> <kbd>↓</kbd> · <kbd>]</kbd> <kbd>[</kbd> <kbd>0</kbd> | Volume; lift, darken or reset the shadows. |
| <kbd>Q</kbd> | Quit. |

</details>

<details>
<summary><b>Build options</b></summary>

```sh
./build.sh                         # Builds and signs build.noindex/FrameGen.app
./build.sh --install --no-build    # Installs the app that is already built
SIGN_IDENTITY=- ./build.sh         # Ad-hoc signature (what CI uses)
build.noindex/FrameGen.app/Contents/MacOS/FrameGen --list   # Modes the card offers
```

Signing uses the first "Apple Development" identity in your keychain, so macOS keeps the camera permission between builds. With an ad-hoc signature it asks again after every build.

</details>

## How it works

A 30 fps game reaches the Mac as a 60 Hz signal with every frame sent twice, and the capture card adds noise, repeats frames and skips copies to catch up. The hard part is knowing *when* to interpolate. FrameGen finds the game's real frames from the images alone, replaces each copy with a generated frame, and draws one image per refresh.

![The pipeline: frames arrive from the card, duplicates are dropped and generated frames take their place on the way to the screen](docs/assets/pipeline.svg)

- **Classify:** The capture queue measures how much each frame changed against the card's own noise floor, and decides whether it is new or a copy. Menus at 60 fps and still images pass through untouched.
- **Interpolate:** A separate queue asks VideoToolbox for the frame in between, in about 12 ms. When the game itself drops below 30 fps, it generates two. The green tint the generator leaves on the picture's edges in camera turns is corrected. The very fastest turns are left alone, because the generator would return a smear.
- **Draw and upscale:** A display-link thread draws exactly one image per refresh, and MetalFX upscales the 1080p frame to the screen's real resolution when the screen is wider and taller than the video.
- **Recover:** An optional reserve and a refill keep the screen fed when the card repeats a frame.

![Real capture-card recordings frame by frame: a 30 fps game alternates new and duplicate frames, and the card sometimes resends a frame and then skips one](docs/assets/cadence.svg)

![Previous real frame, generated frame and next real frame from GTA VI, with a zoom on the buildings that shift between them](docs/assets/generated-frame.png)

On a synthetic scene where the true middle frame is known, the generated frame scores **33.9 dB** PSNR against it, against 19.9 dB for repeating the previous frame ([the test frame](docs/assets/generated-frame-synthetic.png)).

### Sharper on a 4K TV with MetalFX

The capture card delivers 1080p. On a 4K screen, FrameGen upscales every frame, real or generated, with MetalFX spatial upscaling, Apple's GPU upscaler, instead of a plain stretch. It turns on by itself when the screen is wider and taller than the video, and costs about 3 ms of GPU time per frame on an M4, measured while other apps kept it busy. <kbd>R</kbd> switches it off to compare.

![The same GTA VI frame on a 4K screen, stretched on the left and upscaled with MetalFX on the right](docs/assets/metalfx.png)

Every threshold is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), and the measurements behind each decision are in [docs/MEASUREMENTS.md](docs/MEASUREMENTS.md).

## Latency

![Latency budget from frame arrival to light on the screen: 93 ms with the reserve off, 108 ms with it on](docs/assets/latency.svg)

From frame arrival to light on the screen it takes 93 ms, or 108 ms with the reserve on. The card adds about 42 ms of its own from HDMI to the Mac, so the whole chain is about 135 ms, an estimate not yet measured end to end. That is fine for story games, not for competitive play.

## Limitations

- **Delay:** See [Latency](#latency). The sound is not delayed to match the picture.
- **Sharpness:** Generated frames have 0.5 to 0.8 of the sharpness of real ones.
- **1080p, SDR:** 1080p is the largest size Apple's interpolator accepts on an M4, and an 8-bit card cannot carry HDR.
- **Below 30 fps:** When the game drops to 23–29 fps, two frames are generated, but the steps are uneven.
- **Card hiccups:** With the reserve off, a repeated image shows about every 13 s. The reserve (<kbd>S</kbd>) removes it for 16.7 ms more delay.

## FAQ

<details>
<summary><b>Does it work with other games and consoles?</b></summary>

It should work with any 30 fps source over HDMI: PS5 and Xbox games in their quality modes, or a PC capped at 30 fps. Nothing in the code is specific to GTA VI, but only GTA VI on a PS5 has been tested.

</details>

<details>
<summary><b>Why not the TV's motion smoothing, 120 Hz or 4K?</b></summary>

Outside Game mode a TV adds a lot of delay (RTINGS measured 86 ms on an LG) and cannot be tuned. 120 Hz needs three generated frames per game frame, 34 ms of work on an M4, more than the 33 ms between game frames. In 4K the card delivers only 18 fps, and Apple's interpolator stops at 1080p. MetalFX frame interpolation needs motion vectors and depth from the game, which a capture card does not have.

</details>

<details>
<summary><b>Can I try it without a capture card?</b></summary>

Yes. `Tools/interpolation-demo` runs the app's own code on a synthetic scene or any video file and writes the frames as PNG:

```sh
Tools/interpolation-demo/run.sh                                         # Synthetic scene
Tools/interpolation-demo/run.sh --input clip.mp4 --start 12 --duration 5 --video
Tools/record-clip.sh 30 clip.mov                                        # Records 30 s from the card
```

</details>

<details>
<summary><b>How do I see what it is doing?</b></summary>

Start it with a log file. It writes one line per second with frames arrived, new, generated and shown, the delay of each stage and events such as dropped frames. Settings change live through a command file:

```sh
open /Applications/FrameGen.app --args --diagnostics /tmp/frames.txt
echo "s motion=7000" > /tmp/frames.txt.command
```

The format is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#diagnostics).

</details>

## Roadmap

- [ ] Measure the delay end to end with a 240 fps camera, and delay the sound to match.
- [ ] Bring draw-to-screen from 49 ms to 33 ms.
- [ ] Equal steps below 30 fps.
- [ ] A notarized download, so macOS opens it without the security prompt.

## Contributing

FrameGen has been tested on one setup so far. If you run it on another Mac, capture card or game, a [hardware report](https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS/issues/new?template=hardware_report.yml) is the most useful thing you can send, whether it works or not.

Issues and pull requests are welcome; [CONTRIBUTING.md](CONTRIBUTING.md) has the layout and the rules. Run `./test.sh` first (34 checks, most of them against real capture-card recordings), attach the diagnostics log from before and after when a change affects delay or classification, and update the docs in the same change. Every image here is rebuilt by `Tools/readme-assets/build.sh`.

## Credits and license

The code is under the [MIT License](LICENSE). FrameGen is an independent project, not affiliated with or endorsed by Rockstar Games, Take-Two Interactive, Sony Interactive Entertainment or Apple; their names and trademarks are used only to describe compatibility. The GTA VI images are short excerpts of Rockstar Games' official [Grand Theft Auto VI Trailer 2](https://www.youtube.com/watch?v=VQRLujxTm3c), © Rockstar Games, shown only to demonstrate the interpolation and not covered by the MIT License.
