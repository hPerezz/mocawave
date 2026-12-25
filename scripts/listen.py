#!/usr/bin/env python3
"""Moca's ears: listens to a whole track on this Mac and says what sounds in it and when.

Reads one JSON object per line, {"path"}, and answers one per line, {"path", "seconds", "voice", "instruments",
"feel"} or {"path", "error"}. set-agent.py starts it when there is something to hear and lets it go afterwards.
It needs Essentia with TensorFlow and the Discogs-EffNet models: setup-ears.zsh puts both in the folder MOCA_EARS names. Nothing leaves the Mac and no audio file is ever written to.
"""
import json, os, sys, time
from pathlib import Path

RATE = 16000
FEEL = {"danceable": ("danceability", "danceable"), "aggressive": ("mood_aggressive", "aggressive"),
        "relaxed": ("mood_relaxed", "relaxed"), "happy": ("mood_happy", "happy"), "dark": ("timbre", "dark")}


class Ears:
    def __init__(self, models):
        import essentia
        essentia.log.infoActive = essentia.log.warningActive = False
        import essentia.standard as es
        self.es, self.models = es, models
        self.body = es.TensorflowPredictEffnetDiscogs(graphFilename=str(models / "discogs-effnet-bs64-1.pb"), output="PartitionedCall:1")
        self.instruments = self.head("mtg_jamendo_instrument")
        self.voice = self.head("voice_instrumental")
        self.feel = {name: (self.head(file), kind) for name, (file, kind) in FEEL.items()}

    def head(self, name):
        about = json.loads((self.models / f"{name}-discogs-effnet-1.json").read_text())
        model = self.es.TensorflowPredict2D(graphFilename=str(self.models / f"{name}-discogs-effnet-1.pb"),
                                            input=about["schema"]["inputs"][0]["name"], output=about["schema"]["outputs"][0]["name"])
        return model, about["classes"]

    def hear(self, path):
        import numpy as np
        sound = self.es.MonoLoader(filename=path, sampleRate=RATE, resampleQuality=4)()
        seconds = len(sound) / RATE
        body = self.body(sound)
        if len(body) < 4:
            raise ValueError("too short to hear")
        # Sixteen even stretches: enough to tell an intro from a break, long enough to be steady.
        parts = np.array_split(np.arange(len(body)), min(16, len(body)))
        def over_time(head):
            model, names = head
            values = model(body)
            return names, np.array([values[part].mean(axis=0) for part in parts])
        names, voice = over_time(self.voice)
        voice = voice[:, names.index("voice")]
        names, played = over_time(self.instruments)
        heard = {name: {"typical": round(float(np.median(played[:, i])), 2), "peak": round(float(played[:, i].max()), 2),
                        "at": round(seconds * (int(played[:, i].argmax()) + 0.5) / len(parts))} for i, name in enumerate(names)}
        feel = {}
        for name, (head, kind) in self.feel.items():
            names, values = over_time(head)
            feel[name] = round(float(values[:, names.index(kind)].mean()), 2)
        return {"path": path, "seconds": round(seconds), "voice": [round(float(v), 2) for v in voice],
                "instruments": dict(sorted(heard.items(), key=lambda item: -item[1]["peak"])[:12]), "feel": feel}


def main():
    home = Path(os.environ.get("MOCA_EARS") or Path.home() / "Library/Application Support/Mocawave Ears")
    ears = None
    for line in sys.stdin:
        path = json.loads(line)["path"]
        try:
            ears = ears or Ears(home / "models")
            started = time.monotonic()
            answer = ears.hear(path)
            answer["took"] = round(time.monotonic() - started, 1)
        except Exception as error:
            answer = {"path": path, "error": str(error)[:200]}
        print(json.dumps(answer, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
