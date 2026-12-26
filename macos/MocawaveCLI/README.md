# mocawave (CLI)

Mocawave from the command line, for scripts and other agents. Stems go through the **same local dj-stack
agent and the same requests as the app** (`macos/Mocawave/AgentAPI.swift`; the agent and its contract, `docs/stems-contract.md`,
live in the music-tech repo next to dj-stack), so a track separated here opens in Mocawave with its stems ready, and the other way round.

## Build

```sh
macos/MocawaveCLI/build.sh ~/.local/bin/mocawave    # swiftc, no Xcode project needed (Xcode or Command Line Tools)
```

## Commands

| Command | What it does |
|---|---|
| `mocawave stems split <file>... [--model roformer\|demucs6s]` | Queues each file on the agent and returns at once. Cached files come back `ready`. |
| `mocawave stems status <file>...` | `queued` (position) · `running` (progress 0–1, eta s, stage) · `ready` · `error` · `unknown` (not asked yet). Never enqueues. |
| `mocawave stems get <file>... --out DIR [--stems vocals,drums] [--skip-silent] [--force]` | Copies finished stems to `DIR/<file name>/<stem>.flac` + `manifest.json`. Files not ready are reported, not waited for. Already-copied stems aren't downloaded again (`--force` does). |
| `mocawave engine status \| start` | Is the agent up · start it (LaunchAgent `wave.mocawave.agent`, installed by `tools/install-mocawave-agent.sh`). |

Options: `--json` / `--human` (default: JSON when piped, a table on a terminal) · `--agent URL` (default
`$MOCAWAVE_AGENT` or `http://127.0.0.1:47321`).

Exit codes: `0` ok · `1` usage · `2` agent offline · `3` some files not ready or failed.

## Recipe: separate 20 tracks, collect the stems

```sh
mocawave engine start
mocawave stems split ~/Music/set/*.flac                       # all queued, returns immediately
mocawave stems status ~/Music/set/*.flac                      # repeat (e.g. every 30 s) until all "ready"
mocawave stems get ~/Music/set/*.flac --out ./stems --skip-silent
```

The agent separates one track at a time (GPU-bound). BS-Roformer (`roformer`, default) takes about 0.65× the
track's length on an M-series Mac (a 5-minute track ≈ 3 minutes), so 20 tracks ≈ 1 hour. `demucs6s` is faster
and a bit less clean.

## Output (JSON)

An array, one object per file, in argument order. `stems get` on a ready file:

```json
[
  {
    "path": "/Users/me/Music/set/06. Alive.mp3",
    "status": "ready",
    "key": "a882b2c432c907b6",
    "model": "BS-Roformer-SW.ckpt",
    "dir": "/Users/me/stems/06. Alive",
    "stems": [
      { "name": "vocals", "file": "/Users/me/stems/06. Alive/vocals.flac", "bytes": 1743718, "rms_db": -26.98, "silent": false },
      { "name": "bass", "file": "/Users/me/stems/06. Alive/bass.flac", "bytes": 1039925, "rms_db": -16.22, "silent": false }
    ]
  }
]
```

Other statuses carry what applies: `queued` → `position` · `running` → `progress`, `eta`, `stage`
(`loading` · `separating` · `writing`) · `error` → `error`. Fields that don't apply are left out.

Stems: `vocals · drums · bass · guitar · piano · other`, stereo FLAC, 44.1 kHz, 16-bit, sample-aligned with the
source. `silent` = whole-file RMS below −45 dB (the app collapses those lanes); `--skip-silent` doesn't copy them
and lists them under `skipped`.
