# Offline DJ profile experiment

Run from the 1.6 checkout with Python 3 and its standard library.

```sh
python3 -B -m unittest discover -s scripts/tests -p 'test_dj_*.py'
```

Call `backend.dj_pcm.measure_stems(source_sha256, drums_path, bass_path, ranges)` with aligned PCM16 WAVs at their original relative gain and at least two nonoverlapping (start, end) pairs in seconds. Matching format and frame count do not establish sync. The reader computes both stem hashes. A trusted caller must verify that the stems belong to the current mix before passing its lowercase SHA-256 digest.

Pass the resulting measurements to `backend.dj_profile.build_profile(source_sha256, track_info, stems)`. Either evidence input can be None. A track_info envelope needs the same verified source_sha256 and the original sources list. The running agent does not provide this binding. Never attach the current hash to an unverified cached response.

Genre requires a unique fresh audio source with an audio-based classifier reason. Store and file tags cannot supply it. The classifier score sums style outputs and can exceed one. Mix energy uses the existing 1–10 estimate. Section power compares the sum of squared drum and bass RMS with its maximum across supplied ranges. Silence has no dB value. The experimental drums_low_bass_present tag requires drum RMS at most 10% of its own maximum and bass RMS at least 50% of its own maximum. Both stems must have signal somewhere.

Tests validate computation on synthetic inputs. Musical accuracy is unmeasured. The app's cached FLAC stems, running API and Browse queue are not connected yet.
