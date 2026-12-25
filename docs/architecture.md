# Mocawave: what's in it, and what runs where

State of `omaya/stem-midi` (PR #6) on 2026-12-14. `main` is 1.2.

**The idea.** Mocawave is a wave analyzer: open a file, see it, hear it, read its numbers. That part works offline, with
Apple frameworks only and no server. Everything else is **Labs**: experiments we use internally first.

## Features today

| Feature | Module (`Mocawave/`) | Needs a service? | Proposed build |
|---|---|---|---|
| Play, seek, open by drop / Finder / ⌘O | `AudioPlayerViewModel`, `AudioOpenCoordinator`, `AudioDecoding` | no | App Store |
| Waveform, RGB by level | `WaveformAnalyzer`, `WaveformAnalysisCoordinator`, `WaveformView` | no | App Store |
| LUFS, peak dB, real quality | `LUFSMeter`, `WaveformAnalyzer` | no | App Store |
| BPM, key | `BPMAnalysis/` | no | App Store |
| Result cache | `AudioCache` | no | App Store |
| **New UI:** tabs, one window, drawers | `Tabs`, `InspectorDrawers`, `MocaTheme` | no | App Store 1.3 |
| **New UI:** sections and cues, drop moment | `StructureDecoder`, `CueDetector`, `Cues`, `CueFlagsView`, `LowEndListener` | no | App Store 1.3 |
| **New UI:** Camelot wheel | `Camelot`, `CamelotWheelView` | no | App Store 1.3 |
| FLAC, AIFF, Opus `.m4a` | `AudioDecoding` | no | App Store 1.3 |
| Transpose by semitones | `KeyShift` | no | *to decide* |
| Frequency analyzer of the mix | `Modules/FreqAnalyzer/` | no | *to decide* (Labs until then) |
| Bar ruler | `BarRuler` | no | Labs (grid not calibrated) |
| Stem splitter, mixer, export to a DAW | `Stem*`, `LocalEngine` | **stems service** | Labs |
| MIDI from drums and bass, MIDI viewer | `StemMidi`, `Modules/MidiExtractor/` | **MIDI service** | Labs |
| Track info (genre, energy, label, store links) | `TrackInfo*`, `BrandMarks` | **track info service** | Labs |
| `mocawave` command line | `MocawaveCLI/` | stems, MIDI | Labs (not in the app) |

## Front or backend

**Stays in the app (no dependencies).** Anything tied to the audio being played, or fast enough on the user's Mac:

- decoding, playback, transposition, waveform, live meters, live frequency analyzer;
- BPM, key, quality, sections, Camelot;
- tabs, drawers, cache;
- *playing* stems and *showing* MIDI once the files exist. Only making them is heavy.

**Can be a separate backend.** Anything that needs big models, a catalogue, or minutes of work:

| Service | Today | In → out |
|---|---|---|
| Stem separation | local process, `127.0.0.1:47321` | audio → 6 stems |
| MIDI extraction | local process, `127.0.0.1:47322` | stems → MIDI, drum kit, loops, samples |
| Track info | local process, `127.0.0.1:47321` | audio / tags → genre, label, links |
| Mix and style analysis of a set of tracks | offline scripts, no UI | stems + MIDI → JSON |

They're already outside the app and talk to it over HTTP (`AgentAPI`). **Moving them to a server isn't only a URL change:**

- Requests send a **file path** (`POST /stems {path}`), which only works on the same Mac. A server needs upload and download.
- It also needs accounts or keys, a job queue per user, storage with expiry, and a GPU budget.
- The app would need the network entitlement, a privacy policy and App Store privacy answers: it would be uploading users' music.

**Rule:** the app never requires a service. With every service off, the wave analyzer is complete.

## Shipping only what's ready

Today Labs features are hidden by **runtime** flags (`FeatureFlags`). That isn't enough for the App Store. We compiled this
branch as Release with the flags off, and the stems, MIDI and Beatport code and texts are all still in the binary. The
frequency analyzer is even on by default. Apple's guidelines forbid hidden, dormant or undocumented features and treat
hiding them in the binary as grounds for removal, so what isn't ready has to be **left out at compile time**.

It's possible:

1. Move Labs files to `Mocawave/Labs/` and take the Labs code out of `AudioPlayerViewModel` and `ContentView`, behind one
   small interface that is empty in the App Store build.
2. Two build configurations from the same source:

| | App Store (`Release`) | `Labs` |
|---|---|---|
| Labs code | not compiled (`EXCLUDED_SOURCE_FILE_NAMES`) | compiled (`-D MOCA_LABS`) |
| Entitlements | sandbox + read files the user picks | also localhost and `~/Music` |
| Bundle id | `wave.mocawave.app` | its own, so both can be installed |
| Goes to | App Store | our team, signed directly (not through App Store Connect) |

3. A check before each upload that fails if the binary contains Labs text (`stem`, `midi`, `beatport`, `127.0.0.1`) or if
   the entitlements are not exactly the two above.

**Size of the work.** We tried compiling without 13 of the Labs files. The errors stop at `AudioPlayerViewModel`, where about
200 lines mention Labs types; `ContentView` has about 130 more. It's a refactor of those two files, not a rewrite. The Xcode
settings above haven't been tried yet (the machine used for this has no Xcode).
