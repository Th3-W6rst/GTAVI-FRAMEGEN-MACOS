## What changed

<!-- What and why, in a few sentences. Link the issue if there is one. -->

## Tests

<!-- Paste the output of ./test.sh. -->

```text

```

## Diagnostics before and after

<!-- Needed when the change affects delay, classification, generation or drawing. Attach a minute of the log
(open build.noindex/FrameGen.app --args --diagnostics /tmp/frames.txt) from before and after, with your hardware.
Write "Not applicable" when it does not. -->

## Checklist

- [ ] `./test.sh` passes.
- [ ] `SIGN_IDENTITY=- ./build.sh` builds.
- [ ] `Cadence` and `Reserve` still import no AppKit or AVFoundation.
- [ ] Docs updated in this same change (`README.md`, `docs/`), and README images rebuilt if numbers changed.
- [ ] Every sentence in UI text and comments starts with a capital letter.
