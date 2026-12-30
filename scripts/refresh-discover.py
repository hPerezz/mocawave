#!/usr/bin/env python3
"""Brings the newest DJ sets into Discover: python3 scripts/refresh-discover.py

Only for who looks after the database. It reads SUPABASE_ACCESS_TOKEN from .env.local and the address from .env, and calls
mocawave.refresh_discover, which reads the catalogue and writes nothing outside the mocawave schema. Stopping it halfway is
fine: the next run goes on from there.
"""
import json, re, sys, urllib.error, urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]


def saved(file, name):
    try:
        found = re.search(rf"^(?:export )?{name}=(.+)$", (HERE / file).read_text(), re.M)
    except OSError:
        found = None
    if not found:
        sys.exit(f"{name} is not in {file}.")
    return found[1].strip().strip("\"'")


token, project = saved(".env.local", "SUPABASE_ACCESS_TOKEN"), re.match(r"https://([a-z0-9]+)\.", saved(".env", "MOCAWAVE_CLOUD_URL"))
if not project:
    sys.exit("MOCAWAVE_CLOUD_URL is not a Supabase address.")
left = 1
while left:
    call = urllib.request.Request(f"https://api.supabase.com/v1/projects/{project[1]}/database/query", data=json.dumps({"query": "select mocawave.refresh_discover(300) as waiting"}).encode(),
                                  headers={"Authorization": "Bearer " + token, "Content-Type": "application/json", "User-Agent": "Mocawave"})
    try:
        with urllib.request.urlopen(call, timeout=120) as answer:
            left = json.loads(answer.read())[0]["waiting"]
    except urllib.error.HTTPError as error:
        sys.exit(f"The database answered {error.code}: {error.read()[:300].decode(errors='replace')}")
    print(f"{left} sets waiting", flush=True)
