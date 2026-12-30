# API

What Mocawave can do from a chat, and later for the web and Windows. Python 3.9 or newer, with no packages to install. Today it runs on the user's Mac, listens on 127.0.0.1 only, and refuses browsers.

```text
api/
  src/        the code
  config/     settings.py: addresses, limits, models, where files are
  supabase/   the database, one migration after the other, and the function that makes accounts by invitation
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
| `claude.py`, `prompts.py` | Tags and folders, asked of Claude Code |
| `chat.py` | The conversation the app had until build 89. The app no longer calls it |
| `listening.py`, `listen.py`, `parts.py` | Tags, descriptions, voices and solos |
| `cloud.py`, `cloud_bundle.py`, `audio_id.py` | The Supabase copy and recognising a track by its audio |
| `genres.py` | What each artist plays: people's tags in MusicBrainz (through ListenBrainz) and the sets where they are played. Kept in the cloud for everyone |
| `discover.py` | New music, from what DJs play around the person's own. Answers from the cloud with the app closed |
| `versions.py` | `discover_versions` in chat and `/discover/direct` with a `versions` object in Discover. Both take public `artist` and `title`, optional `web` (default false), `style` and `language`. The set catalogue and Apple work without Astra. Web picks require the exact credit in a search result for that URL. |
| `direct.py` | Astra directs the search for new music on the ChatGPT plan, with the web and the tools of Discover. Only what is proven gets to the screen |
| `alike.py` | Artists of the same style as a set or playlist, from ListenBrainz. It gets artists' names and one published song of each |
| `rekordbox.py` | Reads playlists from a copy of the rekordbox database. Never writes |
| `rekordbox_mcp.py`, `rekordbox_tools.py` | Local stdio only. Fresh collection, playlists, history and verified playlist creation or append with a Mac confirmation and backup |
| `rekordbox_app.py` | Validate ordered playlists from the Mac app and resolve local tracks by path |
| `rekordbox_cues.py` | Encode memory and hot cues, verify local cue records and USB analysis files |
| `rekordbox_organize.py` | Rehearse archiving, moving, grouping and explicitly confirmed single-playlist removal |
| `rekordbox_jobs.py` | Persist background USB job progress and verified receipts for local MCP clients |
| `rekordbox_usb.py` | Inspect copies of USB indexes and stage an export with the optional rbx-cli |
| `rekordbox_append.py` | Back up and extend Device Library and OneLibrary separately, then verify both before publishing |
| `worker/` | The offline DJ analysis |

## How a request travels

```text
Claude Code, Codex, ChatGPT for Mac, Claude for Mac
        │  MCP over standard input and output
  connector.py
        │  HTTP on 127.0.0.1
    server.py ── desk.py ──▶ the open app, which does it and answers
```

The app does the work because the audio, the sets and rekordbox are on the Mac.

Discover is the exception: `server.py` hands its tools to `discover.py`, which asks the database and Apple's public
catalogue. The database part is in `supabase/migrations`, the text that teaches a chat to search the web is
`skills/mocawave-track-search/SKILL.md`, and the newest DJ sets come in every morning
(`supabase/migrations/20261226040000_mocawave_discover_daily.sql`; `scripts/refresh-discover.py` does it by hand). The app's Discover screen
asks the same file for rows instead of text, at `/discover/find`, `shop`, `answer`, `kept` and `list`. A kept track is always in the Wishlist; `lists` names the others it is in.
The optional `skills/mocawave-track-search/versions.json` contains public artist and label credits checked by hand for uploads that search engines miss. Each record needs the artist, full version title, source, public tag or timestamp and direct HTTPS page. It starts with six credits for one song. Never populate it from private listening history or wishlist data. Matching entries go through the same ownership and feedback checks as other results.

Genres are kept in `mocawave.discover_artists` (`supabase/migrations/20261226060000_mocawave_genres.sql`): without it, Discover still works, with the genre of Apple.
`/discover/direct` asks GPT-6.3 Astra through `plan.py`. It reads the group, uses `discover_like`, `artists_like` and `propose_tracks`, and searches the web by the
guide in `skills/mocawave-track-search/SKILL.md`, which lists the sources that are good and the ones left out. A track that is not in the sets or in Apple's shop needs
a page that the search returned. OpenAI gets the name of the list and of the published tracks in it, with their notes, stars and comments. `MOCA_DIRECTOR=off` turns it off.
The tags are from [MusicBrainz](https://musicbrainz.org), CC BY-NC-SA 3.0: with credit, not for sale.

## Accounts

An account needs an invitation: `mocawave.invite()` makes the code (only for members with `can_invite`), and the function
`supabase/functions/mocawave-join` turns it into an account and a place in `mocawave.members`. The database rules let
nobody else in. The first person who may invite is set by hand: `update mocawave.members set can_invite = true where user_id = …`.

## Adding a tool

1. Describe it in `src/tools.py`. Say what it does, what it needs and what it never does: a model reads this text.
2. Do it in `macos/Mocawave/DJToolDesk.swift`, or in `DJSetTools.swift` if Moca should have it too. If it needs only the cloud, do it as `discover.py` does.
3. Cover it in `tests/connector-smoke.zsh` or `macos/MocawaveTests/DJToolDeskTests.swift`.

The twelve `LOCAL_REKORDBOX` tools run in a subprocess using the optional reader. HTTP never exposes them. See the [Mac guide](../docs/mocawave-1.6.md) for safeguards and setup. Run the fixture tests with `"$HOME/Library/Application Support/Mocawave rekordbox/.venv/bin/python" -B api/tests/test_rekordbox_mcp.py` from the repository root.

No tool deletes a set, changes a source audio file or shows a key. A tool that costs money says the price first and waits for a yes.

## Next: a remote connector

ChatGPT and Claude on the web or on a phone only reach servers on the internet. That needs a `/mcp` address with sign-in, answering from the cloud data. `tools.py` and `protocol.py` don't depend on the Mac, so both ways can share them. It is not built.
