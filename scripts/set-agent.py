#!/usr/bin/env python3
"""Moca moved to api/src/server.py. A Moca set up before that still starts from here."""
import runpy
from pathlib import Path

runpy.run_path(str(Path(__file__).resolve().parents[1] / "api/src/server.py"), run_name="__main__")
