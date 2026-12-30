"""Everything Moca can be told from outside: ports, models, limits, where things are, and the .env file."""
import os
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PORT = int(os.environ.get("MOCA_SET_AGENT_PORT", "47324"))
MODEL = os.environ.get("MOCA_SET_MODEL", "claude-opus-5-6")
MAX_BODY = 1_000_000
TIMEOUT = 900        # one whole answer
TOOL_TIMEOUT = 120   # one tool in the app
STARTER = os.environ.get("MOCA_STARTER", "mocawave-moca://start")   # what turns Moca on, made by setup-moca.zsh


def find_ears():
    """Where the listening models are: what setup-ears.zsh made, or a dj-stack folder next to this repo."""
    beside = REPO.parent.parent / "dj-stack/pipeline"
    return Path(os.environ.get("MOCA_EARS") or (beside if (beside / "models").is_dir() else Path.home() / "Library/Application Support/Mocawave Ears"))


EARS = find_ears()
READER = Path(os.environ.get("MOCA_REKORDBOX_READER") or Path.home() / "Library/Application Support/Mocawave rekordbox")
LABELS = "http://127.0.0.1:47321/track/info?path="
ENV_FILE = Path(os.environ.get("MOCA_ENV_FILE") or REPO / ".env")
ASTRA = os.environ.get("MOCA_ASTRA_MODEL", "gpt-6.3-astra")
KEY_NAMES = ("OPENAI_API_KEY", "OPEN_API_KEY")
# Astra is the only OpenAI model that takes sound here: on the artist's key, or on their ChatGPT plan. The others are Claude,
# reading what this Mac measured.
LISTENERS = {"astra": None, "chatgpt": None, "opus": "claude-opus-5-6", "sonnet": "claude-sonnet-5-6", "haiku": "claude-haiku-5-5"}
ASTRA_URL = os.environ.get("MOCA_ASTRA_URL", "https://api.openai.com/v1/responses")
ASTRA_PRICE = {"in": 8 / 1e6, "out": 40 / 1e6}   # US$ per token, December 2026
AUDIO = {".mp3", ".wav", ".aac", ".m4a", ".flac", ".aif", ".aiff"}


def saved(*names, file=None):
    """The first of these found in the .env file, or None. Read each time, so a change needs no restart."""
    try:
        lines = (file or ENV_FILE).read_text().splitlines()
    except OSError:
        return None
    for line in lines:
        name, _, value = line.strip().removeprefix("export ").partition("=")
        if name.strip() in names:
            return value.strip().strip("\"'") or None
    return None


def save(name, value, *others):
    """Puts one line in the .env file, which only this user can read. Every other line stays as it was."""
    try:
        lines = ENV_FILE.read_text().splitlines()
    except FileNotFoundError:
        lines = []
    kept = [line for line in lines if line.strip().removeprefix("export ").partition("=")[0].strip() not in (name, *others)]
    if value:
        kept.append(f"{name}={value}")
    target = ENV_FILE.resolve()
    draft = target.with_name(target.name + ".new")
    draft.unlink(missing_ok=True)
    with os.fdopen(os.open(draft, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as file:
        file.write("\n".join(kept) + "\n")
    draft.replace(target)


def made(name, folder):
    """Where the MIDI or the stems made on this Mac are: named in the .env file, or the folders of the programs that make them."""
    usual = REPO.parent.parent / folder, Path.home() / "Library/Caches/MocawaveStudio/v1"
    return [Path(p).expanduser() for p in (saved(name) or "").split(":") if p] or [p for p in usual if p.is_dir()]


def cloud_setting(name):
    """The project of the cloud: the .env file, or cloud.env, which the app people download brings inside."""
    return saved(name) or saved(name, file=REPO / "cloud.env")


def astra_key():
    return saved(*KEY_NAMES)


def listener():
    """Who describes the tracks: astra and chatgpt hear them, a Claude reads what this Mac measured."""
    chosen = saved("MOCA_LISTENER")
    return chosen if chosen in LISTENERS else "astra" if astra_key() else "opus"


def spare_key():
    """The key that goes on when the ChatGPT plan runs out, only if the artist asked for that."""
    return astra_key() if saved("MOCA_PLAN_SPARE") == "key" else None


def director():
    """Whether Astra may search for new music on the ChatGPT plan: yes for who listens with it, unless they turned it off."""
    return listener() == "chatgpt" and saved("MOCA_DIRECTOR") != "off"
