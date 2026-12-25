#!/bin/zsh
# Lets the chats on this Mac use Mocawave: sets, playlists, analysis, stems and MIDI. The same as Settings › Chats.
#
#   zsh scripts/setup-chats.zsh           shows how, and changes nothing
#   zsh scripts/setup-chats.zsh claude    adds it to Claude Code and Claude for Mac
#   zsh scripts/setup-chats.zsh chatgpt   adds it to Codex and ChatGPT for Mac, which share their settings
#   zsh scripts/setup-chats.zsh remove    takes it out of all of them
#
# It needs Mocawave and Moca (scripts/setup-moca.zsh). Mocawave has to be open for most of it.
command -v python3 >/dev/null || { print "Python 3 is missing: xcode-select --install"; exit 1 }
exec python3 -B "${0:A:h:h}/api/src/chats.py" "$@"
