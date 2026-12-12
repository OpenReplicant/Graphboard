"""The window of the agent called "agent" on the board folder given, as text; not recorded in the ledger (a processor
run has no actor of its own). The CLI's  graphboard.py window  records it."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
import window  # noqa: E402

print(window.window(sys.argv[1], record=False)["text"])
