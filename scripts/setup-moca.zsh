#!/bin/zsh
# Lets Mocawave turn Moca on by itself, with no Terminal window to keep open.
#
#   zsh scripts/setup-moca.zsh            # install or update
#   zsh scripts/setup-moca.zsh --remove   # take it out again; sets, notes and the key stay
#
# Two pieces, because the sandboxed app cannot launch programs:
#  1. wave.mocawave.moca, which tells macOS how to run scripts/set-agent.py. It never starts at login, only when asked.
#  2. "Mocawave Moca.app" in ~/Applications, without window or Dock icon, which asks for it when the app opens
#     mocawave-moca://start.
# Both point at this folder: run this again if it moves.
set -euo pipefail
label=wave.mocawave.moca; repo=${0:A:h:h}; domain=gui/$(id -u)
plist=$HOME/Library/LaunchAgents/$label.plist; helper="$HOME/Applications/Mocawave Moca.app"; log=$HOME/Library/Logs/Mocawave/moca.log
register=${LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}

if [[ ${1:-} == --remove ]]; then
    launchctl bootout $domain/$label 2>/dev/null || true
    rm -f "$plist"
    if [[ -d $helper ]]; then "$register" -u "$helper" || true; rm -rf "$helper"; fi
    echo "Moca no longer turns on by itself."
    exit 0
fi

python=${commands[python3]:-}
[[ -n $python ]] || { echo "Python 3 is missing: xcode-select --install"; exit 1; }
xml() { print -rn -- "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
mkdir -p "${plist:h}" "${log:h}" "$HOME/Applications"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array><string>$(xml "$python")</string><string>-B</string><string>$(xml "$repo/scripts/set-agent.py")</string></array>
  <key>WorkingDirectory</key><string>$(xml "$repo")</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>$(xml "$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")</string>
    <key>MOCA_ENV_FILE</key><string>$(xml "${MOCA_ENV_FILE:-$repo/.env}")</string>
  </dict>
  <key>RunAtLoad</key><false/>
  <key>KeepAlive</key><false/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$(xml "$log")</string>
  <key>StandardErrorPath</key><string>$(xml "$log")</string>
</dict>
</plist>
EOF
plutil -lint "$plist" >/dev/null

rm -rf "$helper"; mkdir -p "$helper/Contents/MacOS"
cat > "$helper/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>wave.mocawave.moca-starter</string>
  <key>CFBundleName</key><string>Mocawave Moca</string>
  <key>CFBundleExecutable</key><string>start</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSBackgroundOnly</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>Mocawave Moca</string>
    <key>CFBundleURLSchemes</key><array><string>mocawave-moca</string></array>
  </dict></array>
</dict>
</plist>
EOF
cat > "$helper/Contents/MacOS/start" <<EOF
#!/bin/zsh
# Turns Moca on. Nothing happens when it already is.
launchctl kickstart $domain/$label 2>/dev/null || { launchctl bootstrap $domain ${(q)plist}; launchctl kickstart $domain/$label; }
EOF
chmod +x "$helper/Contents/MacOS/start"
codesign --force --sign - "$helper" 2>/dev/null || true
"$register" -f "$helper"

# The old one leaves first, so an update takes effect.
launchctl bootout $domain/$label 2>/dev/null && sleep 1 || true
launchctl bootstrap $domain "$plist"
echo "Moca now turns on by itself when Mocawave needs it."
