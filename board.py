"""The board, the shared space of the blackboard graph (docs/architecture.md): what modules and interfaces use instead of reaching into a board folder.

    observe, remember     propose changes; the checks and the board's approval setting decide what saves
    decide                a person's judgment on what waits, or an undo
    items, find, recall, context, impact, affected, rollup, query, answer      asking
    waiting, mode, log, ledger, stamp      what waits, who may save, what was done, whether anything changed

A Board is opened for one actor: whoever connected (the person at the command line or the screen, the name an MCP
server was started with). Every line it adds to the ledger names that actor; nothing in a request can. Not here yet:
watch, and allowed (who may see or do what)."""

from pathlib import Path

import answers
import approval
import graph
import graphboard
import ledger as ledgers
import recall as recalling
import storage


class Board:
    def __init__(self, folder, actor=None):
        self.folder = Path(folder).resolve()
        self.actor = actor or ledgers.person(self.folder)

    def observe(self, changes, dry_run=False, **how):
        """Lines saying what saved, what waits and what was refused. HOW: as approval.submit takes it (based_on,
        setting...), but never who: that is the board's actor."""
        return approval.submit(self.folder, changes, dry_run, agent=self.actor, **how)

    def remember(self, *one):
        return approval.remember(self.folder, *one, agent=self.actor)

    def decide(self, verdict, which=None, who=None):
        """VERDICT: approve, reject, same (a held item is the one it was held against) or undo."""
        if verdict in ("approve", "reject"):
            return approval.decide(self.folder, which, verdict == "approve", who, self.actor)
        if verdict == "same":
            return approval.same_as(self.folder, which, who, self.actor)
        if verdict == "undo":
            return approval.undo(self.folder, self.actor)
        raise ValueError(f"no such decision: {verdict!r}")

    def items(self):
        """The whole checked board."""
        return graphboard.build(self.folder)

    def find(self, words="", linked_to=None):
        return graphboard.find(self.folder, words, linked_to)

    def recall(self, message, said=(), limit=20, data=None):
        return recalling.recall(self.folder, message, said, limit, data)

    def context(self, item, hops=1):
        return graph.context(self.folder, item, hops)

    def impact(self, item, hops=0):
        return graph.impact_text(self.folder, item, hops)

    def affected(self, item):
        """As impact, but the records rather than text."""
        return graph.impact(self.folder, item)

    def rollup(self, item, depth=1):
        return graph.rollup(self.folder, item, depth)

    def query(self, sparql):
        return graph.query(self.folder, sparql)

    def answer(self, request):
        """The questions of a decision request that registered queries can answer."""
        return answers.answer(self.folder, request)

    def waiting(self):
        return approval.queue(self.folder)

    def mode(self):
        return approval.mode(self.folder)

    def log(self, last):
        """The latest LAST ledger lines, oldest first; a folder from before the ledger shows its old log."""
        found = ledgers.lines(self.folder)
        if found:
            return found[-last:]
        old = getattr(storage.of(self.folder), "logged", None)
        return [ledgers.from_old(e) for e in old(last)] if old else []

    def ledger(self, since=None, see=False):
        return ledgers.lines(self.folder, since, see)

    def stamp(self):
        return graphboard.stamp(self.folder)
