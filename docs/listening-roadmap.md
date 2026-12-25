# How Moca listens, and what could make it better

December 2026. "Measured" was timed on this Mac (M3 Pro) or read from the bill. "Estimate" was not run.
A track means about 6 minutes.

## Today

1. The app reads title, artist, length, BPM, key and four sound traits from three short excerpts.
2. The local agent (47321), when it is running, adds energy, loudness, groove, style guesses and what the stores say.
3. `api/src/listen.py` measures voice over time, instruments and mood across the whole track. About 2 s a track, free.
4. GPT-6.3 Astra hears the whole track with those measurements beside it and writes 3 to 6 short tags, a description,
   vocals (none, some, lead), genres, moods and moments. About 6 s a track, three at a time, US$ 0.07 to 0.08 (measured).
5. Notes are kept in `DJHeard.json`. Search, set rows, Analyze and Moca all read them. Audio files are never changed.

Without a key, Claude writes the notes from steps 1 to 3. In a first check that path took a quiet falsetto for
"sparse phrases"; Astra heard it as the lead.

## Next layers

| Layer | What it fixes | Time per track | Cost per track | Per 100 tracks |
|---|---|---|---|---|
| Your corrections as examples | Moca learns your words; wrong tags stop coming back | 0 | about US$ 0.01 | US$ 1 (estimate) |
| Timed notes ("vocal enters at 1:32") | Avoids two vocals in one mix; better mix points | +2 s | about US$ 0.02 more | US$ 2 (estimate) |
| Second listen only where step 3 and Astra disagree | Doubtful vocals and instruments | +6 s on some | US$ 0.08 on maybe 1 in 5 | US$ 2 (estimate) |
| Astra with more reasoning | Hard genres and unusual structure | 15 to 30 s | about US$ 0.15 | US$ 15 (estimate) |
| Vocal and melody stems sent beside the full mix | Buried voices, piano or guitar, bass character | +4 min (measured in an old separation log) | about US$ 0.20 | US$ 20 and 6 to 7 h (estimate) |
| Sound fingerprint (MuQ-MuLan or CLAP, local) | "More like this one" by sound; free text search | 2 to 5 s | free | minutes (estimate) |
| Astra in batch mode | Same result, half price, answer within a day | hours | about US$ 0.04 | US$ 4 (estimate) |
| Gemini Flash in place of Astra | Cheap first pass on a huge library | a few seconds | US$ 0.01 to 0.02 | US$ 1 to 2 (estimate) |

Stems alone are not better than the full mix: genre, energy and how the parts fit only exist in the mix. They help as
extra evidence for one question.

## Suggested order

1. Your corrections as examples, and timed notes.
2. Second listen on disagreement.
3. Sound fingerprint.
4. Stems only for tracks already in a set.

Before paying for any of these on the whole library: tag 30 tracks by hand, run both versions and count the wrong tags.

## Limits

- Above 200 unheard tracks (Settings › Analysis can lower it) the app stops and shows the price before listening with Astra.
- The key is added in Settings › Analysis and kept in `.env` at the top of the repo. It is not committed and never printed.
- The audio goes to OpenAI inside each request, with storage of the answer turned off.
