#!/usr/bin/env python3
"""How well rules learned from most episodes predict the ones held back, per action, against predicting that nothing
changes. Also the held-back steps that surprised most: where a slower, more careful look would go."""
import sys
from collections import Counter

import episodes


def show(pair):
    right, total = pair
    return f"{right}/{total}" + (f" ({100 * right / total:.0f}%)" if total else "")


def main(folder):
    learned, held = episodes.split(episodes.load(folder))
    if not held:
        raise SystemExit("not enough episodes to hold any back (needs 5)")
    trees = episodes.learn(learned)
    rows = episodes.judged(trees, held)
    nothing = episodes.judged({}, held)
    print(f"learned from {len(learned)} steps, scored on {len(held)} held back")
    for name, mine in episodes.measure(rows).items():
        print(f"  {name:17} rules {show(mine):18} nothing changes {show(episodes.measure(nothing)[name])}")
    print("by action (changes foreseen):")
    for action in sorted({r[0] for r in rows}):
        print(f"  {action:14} {show(episodes.measure([r for r in rows if r[0] == action])['changes foreseen'])}")
    missed = Counter((r[0], r[1]) for r in rows if r[3] not in r[4])
    print("most often wrong:")
    for (action, feature), n in missed.most_common(5):
        print(f"  {action} on {feature}: {n}")


if __name__ == "__main__":
    main(sys.argv[1])
