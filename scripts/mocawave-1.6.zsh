#!/bin/zsh
# Everything for a day with Mocawave 1.6: builds it when the code changed, installs it in ~/Applications, sets up Moca,
# its AI, to turn on by itself, and opens the app. The window can be closed afterwards.
set -euo pipefail
cd "${0:A:h:h}"
name="Mocawave 1.6"; app="$HOME/Applications/$name.app"; built="$HOME/Library/Caches/MocawaveDev16/DerivedData/Build/Products/Debug/$name.app"
say() { print -P "%B$1%b ${2:-}"; }

# What is missing, before anything slow.
xcodebuild -version >/dev/null 2>&1 || { say "Xcode is missing." "Install it, open it once, then run: sudo xcode-select -s /Applications/Xcode.app"; exit 1; }
[[ $(uname -m) == arm64 ]] || { say "This build needs an Apple silicon Mac."; exit 1; }
claude=$(for c in ${CLAUDE_BIN:-} ~/.claude/local/claude ${commands[claude]:-} ~/.local/bin/claude /opt/homebrew/bin/claude /usr/local/bin/claude; do [[ -x $c ]] && { echo $c; break; }; done)
[[ -n $claude ]] || say "Moca will not talk yet:" "install Claude Code (claude.com/claude-code), run claude and sign in."
if grep -qE '^(export )?OPENAI_API_KEY=.*[^[:space:]"'"'"']' .env 2>/dev/null; then
    [[ -n ${commands[ffmpeg]:-} || -x /opt/homebrew/bin/ffmpeg || -x /usr/local/bin/ffmpeg ]] || say "Astra cannot hear yet:" "brew install ffmpeg"
else
    say "No OpenAI key:" "tracks get no description by ear. To add one: Mocawave › Settings › Analysis."
fi

# The reader of rekordbox playlists comes along when there is a rekordbox to read.
if [[ -f ~/Library/Pioneer/rekordbox/master.db && ! -x ~/Library/Application\ Support/Mocawave\ rekordbox/.venv/bin/python ]]; then
    if (( $+commands[uv] )); then zsh scripts/setup-rekordbox.zsh || say "rekordbox playlists are not available yet:" "zsh scripts/setup-rekordbox.zsh"
    else say "To see your rekordbox playlists here:" "brew install uv, then zsh scripts/setup-rekordbox.zsh"; fi
fi

# Build and install only when something changed.
code=$({ git ls-files -s Mocawave Config App-Info.plist Mocawave.xcodeproj scripts/build-local-dev.zsh; git diff HEAD -- Mocawave Config App-Info.plist Mocawave.xcodeproj; git ls-files -o --exclude-standard Mocawave | xargs -I{} shasum "{}"; } | shasum | cut -d' ' -f1)
mark="$HOME/Library/Caches/MocawaveDev16/installed"
if [[ ! -d $app || $(cat "$mark" 2>/dev/null) != $code ]]; then
    if pgrep -f "$app/Contents/MacOS" >/dev/null; then say "Quit $name first," "then run this again. There is a new version to install."; exit 1; fi
    say "Building…" "the first time takes a few minutes."
    zsh scripts/build-local-dev.zsh >/dev/null
    mkdir -p ~/Applications
    # The new copy is whole before the old one goes away. Sets and notes live outside the app.
    rm -rf "$app.new"; ditto "$built" "$app.new"; rm -rf "$app"; mv "$app.new" "$app"
    echo $code > "$mark"
fi
if zsh scripts/setup-moca.zsh >/dev/null; then
    open "$app"
    say "Mocawave is open." "Moca turns on by itself when you need it. You can close this window."
else
    open "$app"
    say "Mocawave is open." "Moca could not be set up to turn on by itself: keep this window open while you talk to Moca."
    exec python3 -B scripts/set-agent.py
fi
