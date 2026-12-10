# Contributing

Issues and pull requests are welcome, and so are measurements from other Macs, capture cards and games. FrameGen is free and stays free.

## Build and test

You need an Apple Silicon Mac on macOS 26 or later and the Xcode Command Line Tools. There are no other dependencies.

```sh
git clone https://github.com/Th3-W6rst/GTAVI-FRAMEGEN-MACOS.git
cd GTAVI-FRAMEGEN-MACOS
./test.sh                          # Builds and runs the 34 checks, most on real capture-card recordings
./build.sh                         # Builds and signs build.noindex/FrameGen.app
SIGN_IDENTITY=- ./build.sh         # Ad-hoc signature, what CI uses (no certificate needed)
./build.sh --install --no-build    # Copies the built app to /Applications
```

CI runs `./test.sh`, builds the app and builds both demo tools on every push and pull request (`.github/workflows/test.yml`).

## Project layout

| Folder | Content |
| --- | --- |
| `Sources/` | The app: capture, cadence, interpolation, display queue, Metal drawing, diagnostics. One `swiftc` call builds all of it. |
| `Tests/` | `main.swift` and the real recordings in `Tests/data/` (one integer of motion per frame, written by the diagnostics log). |
| `Tools/` | Demos and scripts that reuse the app's own code. See below. |
| `docs/` | `ARCHITECTURE.md` (pipeline, thresholds, diagnostics format), `MEASUREMENTS.md`, `HARDWARE.md` and the README images in `docs/assets/`. |

## Rules

- **Keep `Cadence` and `Reserve` free of AppKit and AVFoundation.** `./test.sh` compiles them alone, which is what keeps them testable.
- **Show the diagnostics log from before and after** when a change affects delay, classification, generation or drawing. Start the app with `open build.noindex/FrameGen.app --args --diagnostics /tmp/frames.txt` and attach about a minute of each.
- **Update the docs in the same change.** If a number, threshold or behavior changes, so does `docs/` and the README. Numbers come from `docs/MEASUREMENTS.md`, from `Tests/data/` or from a run of `Tools/interpolation-demo`, never from memory.
- **Start every sentence with a capital letter** in UI text (labels, badges, notices) and in comments, and in commit messages. The exception is a sentence that starts with a code or file name that is truly lowercase.
- **No third-party dependencies.** The app is native Swift built with `swiftc`.

## Tools

| Tool | Use |
| --- | --- |
| `Tools/interpolation-demo/run.sh` | Runs the app's own `Cadence`, `FrameInterpolator` and `Reserve` on a synthetic scene or on any video file (`--input clip.mp4 --start 12 --duration 5 --video`) and writes the frames as PNG. No capture card needed. |
| `Tools/upscale-demo/run.sh` | Draws a 1920x1080 PNG at 3840x2160 the way the app does, with MetalFX and stretched, and prints the GPU time. |
| `Tools/record-clip.sh` | Records the capture card to a near-lossless clip (`Tools/record-clip.sh 30 clip.mov`), for the demo and for the README images. Needs ffmpeg. |
| `Tools/readme-assets/build.sh` | Rebuilds every image in `docs/assets/` from the recordings and a fresh demo run, optionally from a real clip (`--clip clip.mov --start 12`). Run `--help` for the options. The Python environment lives in `$TMPDIR`, not in the repo. Needs python3 and ffmpeg. |

If you change a number the README shows, rebuild the images with `Tools/readme-assets/build.sh` and commit them with the change.

## Filing a problem

Use the issue forms. A bug report needs the Mac, macOS version, capture card, console and game, and a minute of the diagnostics log. A hardware report is welcome even when everything works: it is how the project learns about setups beyond the one it was built on.

## Pull requests

1. Branch from `main` and keep the change focused.
2. Run `./test.sh` and paste its output in the pull request.
3. Attach the diagnostics logs when delay or classification changes.
4. Update the docs and, if needed, rebuild the README images.
