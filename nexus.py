"""The Nexus interface (docs/architecture.md): what modules and interfaces use instead of reaching into a map folder.

    observe, remember     propose changes; the checks and the map's approval setting decide what saves
    decide                a person's judgment on what waits, or an undo
    items, find, recall, context, impact, rollup, query      asking

So far this stands in front of the file store and changes nothing about how it behaves. Not here yet: the record of
observations, watch, and allowed (who may see or do what)."""

from pathlib import Path

import approval
import graph
import graphboard
import recall as recalling


class Nexus:
    def __init__(self, folder):
        self.folder = Path(folder).resolve()

    def observe(self, changes, dry_run=False, **how):
        """Lines saying what saved, what waits and what was refused. HOW: as approval.submit takes it."""
        return approval.submit(self.folder, changes, dry_run, **how)

    def remember(self, *one):
        return approval.remember(self.folder, *one)

    def decide(self, verdict, which=None, who=None):
        """VERDICT: approve, reject, same (a held item is the one it was held against) or undo."""
        if verdict in ("approve", "reject"):
            return approval.decide(self.folder, which, verdict == "approve", who)
        if verdict == "same":
            return approval.same_as(self.folder, which, who)
        if verdict == "undo":
            return approval.undo(self.folder)
        raise ValueError(f"no such decision: {verdict!r}")

    def items(self):
        """The whole checked map."""
        return graphboard.build(self.folder)

    def find(self, words="", linked_to=None):
        return graphboard.find(self.folder, words, linked_to)

    def recall(self, message, said=(), limit=20):
        return recalling.recall(self.folder, message, said, limit)

    def context(self, item, hops=1):
        return graph.context(self.folder, item, hops)

    def impact(self, item):
        return graph.impact_text(self.folder, item)

    def rollup(self, item, depth=1):
        return graph.rollup(self.folder, item, depth)

    def query(self, sparql):
        return graph.query(self.folder, sparql)
