#!/usr/bin/env python3
"""Add one single-choice answer per recorded PET span: the types AND `not_an_entity` in the same question (the form the
harness found works better than a separate "is it a thing?" question). Reads records.jsonl, writes choice.jsonl
(id -> probabilities). Wire: {"type":"choice","instructions":...,"criteria":{option: description}}."""
import json
import sys
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from pet_record import TYPES

OPTIONS = dict(TYPES, none="the words are not a complete actor, activity or activity data of the process: a fragment, a "
                            "different kind of phrase, or something else")
INSTRUCTIONS = "What is `words`, as used in `message`? Choose the single best option."


def main():
    d, url = Path(sys.argv[1]), sys.argv[2].rstrip("/")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with (d / "choice.jsonl").open("w") as out:
        for n, line in enumerate(open(d / "records.jsonl")):
            r = json.loads(line)
            body = {"model": "local", "state": {"message": r["text"], "words": r["span"]},
                    "questions": {"kind": {"type": "choice", "instructions": INSTRUCTIONS, "criteria": OPTIONS}}}
            req = urllib.request.Request(url + "/v1/systemone", json.dumps(body).encode(), {"content-type": "application/json"})
            a = json.load(opener.open(req, timeout=120))["answers"]["kind"]
            out.write(json.dumps({"id": r["id"], "probabilities": a["probabilities"]}) + "\n"); out.flush()
            if n % 200 == 0:
                print(n, a["choice"], file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()
