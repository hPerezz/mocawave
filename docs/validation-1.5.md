# Mocawave 1.5 · internal review

Build 64 is a local Debug player. This branch builds on the stem MIDI and analyzer stack in #6. Keep the App Store configuration and binary audit in #8 separate.

## Reproduce

On Apple silicon with Xcode installed, run `/bin/zsh scripts/build-local-dev.zsh`. It builds and checks an ad hoc signed app in the user's Library/Caches/MocawaveDev15 directory. It does not install the app. Use an isolated test host for the Swift suite.

```sh
scratch=$(mktemp -d)
xcodebuild test -project Mocawave.xcodeproj -scheme Mocawave \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  -derivedDataPath "$scratch/DerivedData" \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) MOCA_TRACK_INFO MOCA_LIVE_DEV' \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  CODE_SIGN_ENTITLEMENTS=Config/Mocawave.dev.entitlements \
  "PRODUCT_BUNDLE_IDENTIFIER=wave.mocawave.review.$(basename "$scratch").\$(TARGET_NAME:rfc1034identifier)" \
  -only-testing:MocawaveTests
```

Local fixtures affect test availability. Three interoperability tests use a separate isolated Python-enabled host with MOCA_PROPOSAL_PYTHON and MOCA_PROPOSAL_PYTHON_ROOT. The Python publisher, Studio service, separation models, labels service and music library are external dependencies. They are not bundled in this pull request. Studio handles queued stem and guide work. The separate labels service analyses the full mix and can request store metadata. The Mac handles playback and live metering.

## Manual acceptance

- Switch between Mix and Stems during playback and while paused. Check the top edge and transport with both cached lanes and delayed results.
- Zoom the timeline. Pan via trackpad and Shift-wheel. Check vertical scrolling, the playhead and selection. Click a section to loop it. Right-click Loop to try 4, 8 and 16 bars near the end.
- Shift-click two channels without seeking. Press S and M twice each. Verify other channels, text input and switching tabs.
- Inspect vocals, bass and drums. Open the spectrum with MIDI and check that stereo details are opt-in from the graph.
- Audition a compatible review proposal over the same loop. Verify undo, export and that changing files invalidates the previous review.
- Compare level and bass alignment of the original mix and separated playback at 44.1 and 48 kHz. Check solo and mute. Legacy caches may differ in level. Avoid applying inferred gain without headroom checks.
- For #9, compare toms and bass reattacks against annotated examples. For #10, test restart, cancellation, duplicate jobs and missing local services.

Album-level production analysis is separate from the player UI. DJ library and set preparation belong to 1.6.

## First waveform on a cache miss

For a four-minute stereo MP3, a standalone Debug comparison measured 5.80 s before and 0.439 s after the change, with a first partial result at 0.080 s. This single-file measurement covers analysis only. It excludes opening the window, cache lookup and screen painting. All 2,000 final Float values matched byte for byte.

Use a new file to check progressive drawing, then reopen it to check the cache. Switch tabs and files quickly during analysis. Partial samples must stay on the correct timeline and must never be used for cache writes or cue detection.
