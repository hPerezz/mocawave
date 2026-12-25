# API

What Mocawave can do, for Moca, for other chats, and later for the web and Windows. Python 3.9 or newer, with no packages to install. Today it runs on the user's Mac, listens on 127.0.0.1 only, and refuses browsers.

```text
api/
  src/        the code
  config/     settings.py: addresses, limits, models, where files are
  supabase/   the database, one migration after the other
  tests/      each file runs by itself: zsh api/tests/server-smoke.zsh
```

| File in `src/` | What it does |
|---|---|
| `tools.py` | **The catalogue.** Every tool: its name, what it takes, whether it only reads. One list for every chat |
| `protocol.py` | MCP, in its 2026-07-28 version and in the ones that start with `initialize` |
| `server.py` | The local server: Moca's chat, listening, settings, stems and MIDI from the cloud, and `/mcp` |
| `desk.py` | Takes a chat's request to the open app and brings the answer back |
| `connector.py` | What a chat starts on this Mac. Speaks over standard input and output, and wakes Moca |
| `chats.py` | Adds the connector to Claude (Code and Mac) and ChatGPT (Codex and Mac), or takes it out |
| `chat.py`, `claude.py`, `prompts.py` | Moca's conversation inside the app |
| `listening.py`, `listen.py`, `parts.py` | Tags, descriptions, voices and solos |
| `cloud.py`, `cloud_bundle.py`, `audio_id.py` | The Supabase copy and recognising a track by its audio |
| `rekordbox.py` | Reads playlists from a copy of the rekordbox database. Never writes |
| `worker/` | The offline DJ analysis |

## How a request travels

```text
Claude Code, Codex, ChatGPT for Mac, Claude for Mac
        │  MCP over standard input and output
  connector.py
        │  HTTP on 127.0.0.1
    server.py ── desk.py ──▶ the open app, which does it and answers
```

Moca's own chat uses the same catalogue and the same code in the app. The app does the work because the audio, the sets and rekordbox are on the Mac.

## Adding a tool

1. Describe it in `src/tools.py`. Say what it does, what it needs and what it never does: a model reads this text.
2. Do it in `macos/Mocawave/DJToolDesk.swift`, or in `DJSetTools.swift` if Moca should have it too.
3. Cover it in `tests/connector-smoke.zsh` or `macos/MocawaveTests/DJToolDeskTests.swift`.

What no tool does, on purpose: write to rekordbox, delete a set, change an audio file, show a key. A tool that costs money says the price first and waits for a yes.

## Next: a remote connector

ChatGPT and Claude on the web or on a phone only reach servers on the internet. That needs a `/mcp` address with sign-in, answering from the cloud data. `tools.py` and `protocol.py` don't depend on the Mac, so both ways can share them. It is not built.
