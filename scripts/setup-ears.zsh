#!/bin/zsh
# Optional. Puts the local listening models on this Mac: they measure voice, drums and mood for the 1 to 5 levels, and
# let Moca describe tracks without an OpenAI key. Downloads about 25 MB of models and 300 MB of Python packages.
# The models come from Essentia (essentia.upf.edu) under CC BY-NC-SA 4.0: not for commercial use.
set -euo pipefail
ears=${MOCA_EARS:-$HOME/Library/Application Support/Mocawave Ears}
source=${MOCA_MODELS_URL:-https://essentia.upf.edu/models}
[[ $(uname -m) == arm64 && $(sw_vers -productVersion | cut -d. -f1) -ge 15 ]] || { echo "This needs an Apple silicon Mac with macOS 15 or later. Mocawave works without it."; exit 1; }
command -v uv >/dev/null || { echo "Install uv first: brew install uv"; exit 1; }
mkdir -p "$ears/models"
[[ -x $ears/.venv/bin/python ]] || uv venv --quiet --python 3.12 "$ears/.venv"
uv pip install --quiet --python "$ears/.venv/bin/python" ${=MOCA_PIP_FLAGS:-} essentia-tensorflow==2.1b6.dev1389 "numpy<3"
get() {   # path on the server, sha256
    local file="$ears/models/${1:t}"
    if [[ ! -f $file ]]; then
        curl --fail --silent --show-error --location --retry 2 -o "$file.part" "$source/$1"
        [[ $(shasum -a 256 "$file.part" | cut -d' ' -f1) == $2 ]] || { rm -f "$file.part"; echo "${1:t} is not the expected file."; exit 1; }
        mv "$file.part" "$file"
    fi
}
h=classification-heads
get feature-extractors/discogs-effnet/discogs-effnet-bs64-1.pb 3ed9af50d5367c0b9c795b294b00e7599e4943244f4cbd376869f3bfc87721b1
get $h/mtg_jamendo_instrument/mtg_jamendo_instrument-discogs-effnet-1.pb 2e8c3003c722e098da371b6a1f7ad0ce62fac0dcfc09c7c7997d430941196c2a
get $h/mtg_jamendo_instrument/mtg_jamendo_instrument-discogs-effnet-1.json 7d02204c6451b5615e2968ec6364bbae3b915c886e608f05f00d3a38dc5177c4
get $h/voice_instrumental/voice_instrumental-discogs-effnet-1.pb c8033548e17c292874265db62e82a051247768d10375a35a769e7bf695f16acf
get $h/voice_instrumental/voice_instrumental-discogs-effnet-1.json 43ac2c3b055dfaed20f6232e0f10636c287f1c5a6e5bd02c5585860031964c8f
get $h/danceability/danceability-discogs-effnet-1.pb e1251f02cdc846445e2bc1fb3fe9963e32728c5c000e009188ae47c8963cb4c4
get $h/danceability/danceability-discogs-effnet-1.json 589e61dc05f0d7935be4b5fa7ab4341e5dc7cfecc6898f83503558564790cd75
get $h/mood_aggressive/mood_aggressive-discogs-effnet-1.pb 7705284e3a67f23f04d3f2fd75e18a82c0e70db8875b7b6f7061f2432de80858
get $h/mood_aggressive/mood_aggressive-discogs-effnet-1.json 81773e95d78db1b93283d73b2d06344d1ff79685b57d9428a40d47fdfcf537b8
get $h/mood_relaxed/mood_relaxed-discogs-effnet-1.pb 2c5aa6666b58fe80429a2dc677a135e9995922889b5a399af87d1c15f0ebb71d
get $h/mood_relaxed/mood_relaxed-discogs-effnet-1.json 86c0fe1c2c6d49bf08537bc2d3a602204feaede011ed119c1fc6c36270f60e6a
get $h/mood_happy/mood_happy-discogs-effnet-1.pb de322aee7f4da29ecbd149c86e7964bd6fabe41ca85698a0be40a39d49e88633
get $h/mood_happy/mood_happy-discogs-effnet-1.json ed4601bc396b23367d29cf45aa327366cdfdbd3e2baeb7a3f7893237f1ffd9e6
get $h/timbre/timbre-discogs-effnet-1.pb 0e474d9b297a6b76917a9260618d44d336ecb103560e66b785231cf69ff67a25
get $h/timbre/timbre-discogs-effnet-1.json 7bc71d932b4bd1254de9941d169c3b5b6daf5aaec7b3eeb6787b87f395b6d053
echo "Moca can hear on this Mac now. To start it again: zsh \"${0:A:h}/setup-moca.zsh\""
