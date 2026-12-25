#!/bin/zsh
# The starter is written whole, points at this folder, never starts at login, and goes away again. Nothing real is touched.
set -euo pipefail
repo=${0:A:h:h:h}; temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
mkdir -p "$temp/bin" "$temp/home & co"; home="$temp/home & co"
for name in launchctl lsregister; do print -r -- "#!/bin/zsh
print -r -- $name \"\$@\" >> '$temp/calls'" > "$temp/bin/$name"; chmod +x "$temp/bin/$name"; done
go() { HOME="$home" PATH="$temp/bin:$PATH" LSREGISTER="$temp/bin/lsregister" MOCA_ENV_FILE="$temp/my.env" "$@"; }
go zsh "$repo/scripts/setup-moca.zsh" >/dev/null
plist="$home/Library/LaunchAgents/wave.mocawave.moca.plist"; helper="$home/Applications/Mocawave Moca.app"
[[ $(plutil -extract ProgramArguments.2 raw "$plist") == "$repo/scripts/set-agent.py" ]]
[[ -x $(plutil -extract ProgramArguments.0 raw "$plist") ]]
[[ $(plutil -extract RunAtLoad raw "$plist") == false && $(plutil -extract KeepAlive raw "$plist") == false ]]
[[ $(plutil -extract EnvironmentVariables.MOCA_ENV_FILE raw "$plist") == "$temp/my.env" ]]
[[ $(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$helper/Contents/Info.plist") == mocawave-moca ]]
grep -q "bootstrap gui/$(id -u) $plist" "$temp/calls"
if grep -q kickstart "$temp/calls"; then echo "setup must not start Moca"; exit 1; fi
go "$helper/Contents/MacOS/start"; grep -q "kickstart gui/$(id -u)/wave.mocawave.moca" "$temp/calls"
go zsh "$repo/scripts/setup-moca.zsh" --remove >/dev/null
[[ ! -e $plist && ! -e $helper ]]
echo "PASS: starter written, asked for and removed"
