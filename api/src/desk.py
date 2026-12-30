"""Where other chats meet the app: Mocawave waits here, and what a chat asks goes to it and comes back."""
import contextlib, os, queue, subprocess, threading, time

from chat import Turn

APP = os.environ.get("MOCA_APP", "wave.mocawave.app.alpha16")
CLOSED = ("Mocawave is closed, so this was not done. If the person agrees, open_mocawave opens it, or they can open it themselves.")
BEAT = 15       # seconds between signs of life while nothing is asked
OPENING = 30    # seconds for the app to open and come here

lock = threading.Lock()
seated = None   # the Seat of the app that is open


class Seat(Turn):
    def asked(self, gone):
        """What to send the app, one event at a time, until it leaves or another copy of it comes."""
        last = time.monotonic()
        yield {"type": "hello"}
        while not self.over and not gone():
            try:
                yield self.events.get(timeout=0.5)
            except queue.Empty:
                if time.monotonic() - last < BEAT:
                    continue
                yield {"type": "beat"}
            last = time.monotonic()


@contextlib.contextmanager
def sitting():
    global seated
    seat = Seat()
    with lock:
        if seated:
            seated.over = True
        seated = seat
    try:
        yield seat
    finally:
        seat.over = True
        with lock:
            if seated is seat:
                seated = None


def opened():
    """Opens the app behind whatever is in front, and waits for it to come here."""
    if seated:
        return {"text": "Mocawave is already open.", "error": False}
    done = subprocess.run(["/usr/bin/open", "-g", "-b", APP], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if done.returncode:
        return {"text": "Mocawave is not installed on this Mac.", "error": True}
    deadline = time.monotonic() + OPENING
    while time.monotonic() < deadline:
        if seated:
            return {"text": "Mocawave is open.", "error": False}
        time.sleep(0.2)
    return {"text": "Mocawave opened but is not answering. It may be an older version, from before it could work with other chats.", "error": True}


def status(state):
    cloud = state.get("cloud") or {}

    def said(yes, good, bad):
        return good if yes else bad
    return "\n".join([
        said(seated, "Mocawave is open.", "Mocawave is closed. Everything except this, open_mocawave and Discover needs it open."),
        "Listening: " + ("OpenAI's model on the ChatGPT plan, at no charge" if state["astra"] and state.get("listener") == "chatgpt"
                          else "OpenAI's model, which costs money for each new track" if state["astra"] else "Claude, from what this Mac measures"),
        "Claude Code: " + said(state["claude"], "installed", "not installed, so Moca cannot answer inside the app"),
        "Cloud copy: " + said(cloud.get("ready") and cloud.get("email"), "signed in", "off")])


def run(name, given, state):
    if name == "open_mocawave":
        return opened()
    seat = seated
    if name == "mocawave_status":
        text = status(state())
        more = seat.call(name, given) if seat else None
        return {"text": text + ("\n" + more["text"] if more and not more["error"] else ""), "error": False}
    return seat.call(name, given) if seat else {"text": CLOSED, "error": True}
