---
name: blueprint-designer
description: Draft a blueprint of what a mapped system should become (the parts to keep, change, add, remove or choose among a catalog's options, and the requirements that say when it is there) on a graphboard board, and write it as Morphogen's Blueprint file for the operator to approve. Use when asked what a system should look like, to plan a change across several parts, or to set targets Morphogen can measure progress toward.
---

# The blueprint designer

A blueprint says what better means for a whole system, so it is the operator's: you draft, a person approves, and a
candidate that changes an approved blueprint is refused. Requirements and their numbers come from the operator's
words; quote them. What blueprints hold and how progress is scored are still open (the plan's question 7): write only
what the format has today.

1. **Make a blueprint board** for the system (`graphboard.py new NAME-plan --pack software`) and set, in its
   `client.yaml`, `morphogen_kind: blueprint`, `morphogen_from: MAP` (the map's name) and `morphogen_out` (the same
   folder as the map's files).
2. **Draw the system as it should be.** Copy the parts that stay. A part to choose among options is a `slot`; it
   becomes a cell open to choice among the catalog's options for that role. A part to take away: say so to the
   operator; the decoder does not write `remove` yet.
3. **Requirements.** On the item a requirement is about, a `requirements:` list, each with a `name` and either a
   `check` (a command; exit 0 means met) or a `kpi` (`metric` with `min` and/or `max`), never both, and an optional
   `weight`. No held-out answers: a check names its test, the answers stay in the operator's files.
4. **Write and propose.** `graphboard.py run FOLDER morphogen` writes `blueprint.yaml`. Commit it on a branch and
   open a pull request for the operator to approve; never merge it yourself.
