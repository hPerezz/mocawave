"""One answer of Moca: events for the app on one side, tool calls from Claude on the other."""
import json, queue, secrets, time

from claude import Failure, explain
from config.settings import TOOL_TIMEOUT



class Turn:
    """One answer: events for the app on one side, tool calls from Claude on the other."""
    live = {}      # secret -> Turn
    waiting = {}   # call id -> queue for its result

    def __init__(self):
        self.secret = secrets.token_urlsafe(24)
        self.events = queue.Queue()
        self.over = False

    def call(self, name, arguments):
        call = secrets.token_urlsafe(12)
        Turn.waiting[call] = answer = queue.Queue()
        self.events.put({"type": "tool", "call": call, "name": name, "input": arguments})
        deadline = time.monotonic() + TOOL_TIMEOUT
        try:
            while not self.over and time.monotonic() < deadline:
                try:
                    return answer.get(timeout=0.5)
                except queue.Empty:
                    pass
            return {"text": "Mocawave did not answer.", "error": True}
        finally:
            Turn.waiting.pop(call, None)

    def read(self, child):
        """Turns Claude Code's stream into the few events the app needs."""
        failure = None
        finished = False
        for line in child.stdout:
            try:
                event = json.loads(line)
            except ValueError:
                continue
            kind = event.get("type")
            if kind == "stream_event":
                inner = event.get("event") or {}
                if inner.get("type") == "content_block_start" and (inner.get("content_block") or {}).get("type") == "text":
                    self.events.put({"type": "block"})
                delta = inner.get("delta") or {}
                if inner.get("type") == "content_block_delta" and delta.get("type") == "text_delta":
                    self.events.put({"type": "text", "text": delta.get("text", "")})
            elif kind == "assistant" and event.get("error"):
                failure = explain(str(event["error"]))
            elif kind == "result":
                finished = True
                if event.get("is_error") and not failure:
                    failure = explain(str(event.get("result") or event.get("subtype") or ""))
        child.wait()
        if not finished and not failure:
            failure = Failure("failed", "Claude stopped before finishing. Try again.")
        self.events.put({"type": "error", "error": failure.code, "message": str(failure)} if failure else {"type": "done"})
