# Offline DJ profile experiment

Run from the 1.6 checkout with Python 3 and its standard library.

```sh
python3 -B -m unittest discover -s api/tests -p 'test_dj_*.py'
```

Call `api.src.worker.dj_pcm.measure_stems(source_sha256, drums_path, bass_path, ranges)` with aligned PCM16 WAVs at their original relative gain and at least two nonoverlapping (start, end) pairs in seconds. Matching format and frame count do not establish sync. The reader computes both stem hashes. A trusted caller must verify that the stems belong to the current mix before passing its lowercase SHA-256 digest.

Pass the resulting measurements to `api.src.worker.dj_profile.build_profile(source_sha256, track_info, stems)`. Either evidence input can be None. A track_info envelope needs the same verified source_sha256 and the original sources list. The running agent does not provide this binding. Never attach the current hash to an unverified cached response.

Genre requires a unique fresh audio source with an audio-based classifier reason. Store and file tags cannot supply it. The classifier score sums style outputs and can exceed one. Mix energy uses the existing 1–10 estimate. Section power compares the sum of squared drum and bass RMS with its maximum across supplied ranges. Silence has no dB value. The experimental drums_low_bass_present tag requires drum RMS at most 10% of its own maximum and bass RMS at least 50% of its own maximum. Both stems must have signal somewhere.

Tests validate computation on synthetic inputs. Musical accuracy is unmeasured. The app's cached FLAC stems and running API remain independent of this experiment. Browse can read published profiles as described below.

## FLAC verification pilot

With NumPy and SoundFile available, run the same discovery command to include the synthetic FLAC tests. The WAV-only tests still run without those packages.

Call `api.src.worker.dj_flac.measure_flac(source_path, stem_dir, manifest, ranges)` with an explicitly selected local mix, an aligned pair of FLAC stems, a trusted manifest from the separation job and section boundaries in seconds. Pass the measurements to `build_profile` as above. No server request is involved.

The experimental version 2 manifest adds a lowercase SHA-256 digest of the complete encoded file under `source.sha256` and each `stems[].sha256`. Keep `source.size`, `model`, `sample_rate`, and stem fields `name`, `file`, `bytes`. The reader uses fixed filenames drums.flac and bass.flac. The Swift client preserves the optional digests when caching a manifest. Preservation alone does not verify a file.

The running separator still emits version 1. Its manifests remain usable for existing playback but are ineligible for this FLAC profile. Do not promote historical entries by hashing whatever files happen to be present. A future producer must bind source bytes before splitting, check stability through completion and publish digests with the resulting stems. Reused stems need their own verified lineage. Matching hashes establish agreement with a trusted manifest, not musical alignment or authenticity of an arbitrary manifest.

## Fresh separation pilot

`api.src.worker.dj_split.run_split(source_path, output_dir, model, separate)` creates a new output directory under an existing parent. The supplied synchronous separator must be trusted to derive all six FLAC files from the supplied source. It receives two Paths, the resolved source and the new directory. It must finish and close its outputs before returning and leave manifest creation to the wrapper. The wrapper requires SoundFile support for the source format.

The wrapper checks the source before and after separation, measures the six outputs and publishes manifest.json last using an exclusive hard link. The destination filesystem must support hard links. The six stems must match in sample rate, channel count and frame count. The half-second source duration tolerance follows the current separator and cannot detect smaller offsets. A failed job may leave audio for inspection. Use a new destination for retries.

The following test exercises a synthetic separator, Swift manifest decoding and re-encoding, and Python measurement of the original temporary FLACs using the re-encoded manifest. Set PYTHON to an environment with NumPy and SoundFile. Swift compilation requires macOS.

```sh
PYTHON=../../midi-agent/.venv/bin/python zsh api/tests/djsplit-bridge.zsh
```

The live separator and its seed path remain unchanged. This test does not run a separation model.

## Fresh mix analysis

`api.src.worker.dj_mix.analyze_profile(source_path, analyze, classify, taxonomy)` binds the result to a local source. Supply a trusted synchronous analyzer that computes fresh djpipe features from the supplied path. The adapter cannot detect a callback that misrepresents old features as fresh. Do not pass a service lookup, catalog entry or TrackInfo response. The classifier receives an empty file genre argument so embedded tags cannot override its style and BPM rules.

Pass `stem_dir`, `manifest` and `ranges` together to add source-matched measurements. A different source digest or size stops work before analysis. Without these inputs the profile is mix-only. A withheld genre can coexist with measured energy. The result is a proposed crate under the supplied taxonomy, whose rules can group several musical genres.

The optional local rules test uses the dj-stack classifier with synthetic feature values and a temporary source. It does not start the analyzer, load weights, evaluate musical accuracy or change the user's library.

```sh
zsh api/tests/djmix-rules.zsh
```

## Local profile publication

`api.src.worker.dj_publish.publish_profile(source_path, output_dir, analyze, classify, taxonomy, *, stem_dir=None, manifest=None, ranges=None)` invokes the fresh mix adapter with its same trusted synchronous callbacks and optional verified stem evidence. Supply an existing local output directory (its final component cannot be a symbolic link). The helper returns the absolute Path of the JSON file.

The filename is the lowercase SHA-256 of the UTF-8 absolute path after lexical normalization of path components, followed by `.json`. On macOS, the helper also drops an initial /private component when the resulting alias identifies the same existing file, matching Foundation's standardized paths. Other parent aliases are preserved. The source's own digest is recorded in the schema 1 profile payload. The helper serializes the schema 1 profile without adding fields, checks the original file identity and full SHA-256 again immediately before publication, and atomically replaces the sidecar in the destination directory. Failed analysis or verification leaves an existing sidecar in place. Repeated successful publications replace the old profile.

Use a trusted local directory and trusted callbacks. Atomic replacement prevents partially written sidecars from being read, but a source may change after verification or publication. Readers need to verify its current digest. For Browse, explicitly choose its local DJAnalysis/Profiles directory. The analysis queue reads a candidate profile when processing an enqueued source and verifies the current source digest before exposing its fields. The queue does not schedule profile analysis or separation jobs automatically. This wrapper does not invoke a separation model.

The following synthetic bridge exercises Python publication and Swift queue consumption without starting the app.

```sh
PYTHON=../../midi-agent/.venv/bin/python zsh api/tests/dj-profile-bridge.zsh
```

## Explicit offline analysis worker

Run manually from the checkout using the already provisioned dj-stack Python environment:

```sh
../../dj-stack/pipeline/.venv/bin/python -B -m api.src.worker.dj_worker \
  --cache "$HOME/Library/Containers/wave.mocawave.app.alpha16/Data/Library/Application Support/Mocawave-1.6/DJAnalysis" \
  --root "/absolute/path/to/approved/music" \
  --pipeline ../../dj-stack/pipeline
```

Use the application's actual DJAnalysis cache directory. Both the cache and
approved music root must exist. Add `--once` to process currently available
requests and exit. The worker polls once per second and runs one analysis at a
time. It uses local djpipe models with a disk-only model resolver. Missing
weights or dependencies require separate preparation; the worker cannot fetch
models. It runs without calling separation, starting a service or accessing the
catalog. Stop it with Ctrl-C. The polling worker holds an exclusive advisory
lock on `.worker.online` throughout its lifetime, including between requests
and during analysis. Browse uses the lock to distinguish an active worker from
a stale file after exit or process death. `--once` can service existing jobs
but does not advertise availability for new jobs. The separate `.worker.lock`
continues to serialize request processing. Leave both lock files in place.

Requests are schema 1 JSON files under Requests with UUID filenames and fields
`path` (absolute local audio path) and `created` (Unix seconds). The worker
validates the request size and age, approved root and regular audio file.
It writes its terminal status atomically under Responses with the same
filename. Successful jobs publish content-verified profiles under Profiles,
using the fresh mix-only analysis path. Completed requests are skipped while
their responses exist. The application owns request and response cleanup.
