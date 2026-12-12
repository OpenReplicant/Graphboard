"""Score salience in one agent's window state from the ledger (window.salience_rule): items the agent used go up, items
shown turn after turn and never used go down. Window state only: board.yaml and the ledger are not touched.

    salience.py FOLDER [AGENT]      AGENT defaults to "agent"; prints id and salience, highest first"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
import window  # noqa: E402

scores = window.score_salience(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "agent")
print("\n".join(f"{v:.3f}  {i}" for i, v in sorted(scores.items(), key=lambda p: (-p[1], p[0]))) or "nothing shown yet")
