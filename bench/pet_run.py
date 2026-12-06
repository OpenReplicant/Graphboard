#!/usr/bin/env python3
"""Replay the policy over recorded PET spans; no model, no network. Prints `id<TAB>label<TAB>call` per span."""
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pet_policy

for line in open(os.path.join(os.environ["MORPHOGEN_INPUTS"], "records.jsonl")):
    r = json.loads(line)
    label, call = pet_policy.route(r)
    print(f"{r['id']}\t{label}\t{call}")
