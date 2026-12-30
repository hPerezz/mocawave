#!/bin/zsh
# Lets Mocawave read the playlists of the rekordbox 6 or 7 on this Mac. Downloads about 25 MB of Python packages, kept in
# their own folder. The reader is pyrekordbox (MIT, not made by AlphaTheta). It only ever opens a copy of the database.
set -euo pipefail
reader=${MOCA_REKORDBOX_READER:-$HOME/Library/Application Support/Mocawave rekordbox}
command -v uv >/dev/null || { echo "Install uv first: brew install uv"; exit 1; }
mkdir -p "$reader"
[[ -x $reader/.venv/bin/python ]] || uv venv --quiet --python 3.12 "$reader/.venv"
uv pip install --quiet --only-binary :all: --python "$reader/.venv/bin/python" pyrekordbox==0.5.0 sqlcipher3-wheels==0.5.7 sqlalchemy==2.1.10 numpy==2.5.5
echo "Mocawave can read your rekordbox playlists now."
