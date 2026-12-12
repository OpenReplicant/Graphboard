"""Apply the board's keeps.retention rules once (window.retention): evict (out of an agent's next window) and archive
(out of board.yaml into .graphboard/archive/, ledgered, undone by restore). None unless the board declares them.

    retention.py FOLDER [ACTOR] [AGENT]     ACTOR (who archives, default "retention"); AGENT (whose window an evict
                                            touches, default "agent")"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
import window  # noqa: E402

args = sys.argv[1:] + [None, None]
print("\n".join(window.retention(args[0], args[1] or "retention", args[2] or "agent")) or "no retention rules apply")
