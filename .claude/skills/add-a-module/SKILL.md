---
name: add-a-module
description: Add a part to Graphboard - a source that reads a new kind of file or system into the graph, a kind of file for the folder source, a step that reacts to changes, an expectation of what should be so, or words for a new kind of thing. Use when somebody wants the graph to read, follow, react to or check something that it does not yet.
---

# Add a part to Graphboard

Anything can be in the graph when three things are there: words for it (a vocabulary), a part that brings it in, and tests that hold the part to
what its interface promises. Read `CLAUDE.md` first; its rules hold here.

## 1. Which part

| What is wanted | Part | Promise | Follow this one |
| --- | --- | --- | --- |
| read a new kind of file in a folder | a clause of `kind/3` in `lib/graphboard/source/folder.ex`, with a module in `source/folder/` when it is more than some lines | text, tables, or a shape of its own; or `{:error, why}` | `folder/word.ex` (text), `folder/sheet.ex` (things and links of its own) |
| read another system or format | a source: a module with `Graphboard.Source`, and a line in `Graphboard.Load` | `lib/graphboard/source.ex` | `source/decisions.ex` (small) |
| follow it as it changes | `look/1` and `read/2` of that source | `lib/graphboard/source.ex`, `watch.ex` | `source/folder.ex` |
| react to a change in the graph | a step: any HTTP server, or a module with `Graphboard.Step` | `docs/steps.md` | `step/embed.ex` |
| notice what should be so and is not | an expectation: nothing to write, only to say | `lib/graphboard/expectation.ex` | its moduledoc |
| let people and agents do something about a kind of thing | an action: nothing to write, only to say | `lib/graphboard/action.ex` | its moduledoc |

A kind of file that states more than text, such as who it is from, also needs its things and links in `read/2`. Its ending comes out of the list of what is not read.

Take the first that will do. An expectation, an action or an HTTP step needs no change here. If a program already gives what is wanted as one of the kinds that are read, such as
.csv, use that.

## 2. Look before you write

- Read the format's own specification, not only an example. Say in the moduledoc which you followed.
- Prefer what is here: Erlang's `:xmerl_sax_parser`, `:zip`, `JSON`. A new dependency, or a program in the image, is the owner's decision: ask.
- What strangers write is not trusted. A program that reads it runs through `Folder.Outside`; what is parsed here runs
  inside `within/1` of `folder.ex`, which limits time and memory; XML is parsed with `:skip_external_dtd, :disallow_entities`; every size has a limit.

## 3. Words

- Look at the inserts into `term` in `priv/sql` for a kind that means it. Most often there is one. Add one only when none says it without losing something that
  somebody will ask for, and say in the pull request what would be lost.
- A new kind has the `iri` of a published term, and belongs to a vocabulary. Add it in the next file of `priv/sql`; never edit one that is on `main`. Follow the newest of them:
  since `014_concepts.sql` what a link may join is in `term_ends`, and `term` has a `vocabulary`.

## 4. What every source keeps to

- A thing's **key** says the same thing the next time, and does not depend on its place when the source has a better name for it. Keys begin with the name that was given
  for the source, and `under` says that beginning. What several sources may name, such as a person, has a key that they share (an address rather than a name), and is
  then not forgotten with the source: say so in `docs/spec.md`.
- What the source states is `confirmed`. What was found or guessed, or what the format often has wrong, is `provisional`.
- Try whether a question finds the new things by the names that people use for them (`lib/graphboard/names.ex`).
- **Again changes nothing.** What has gone is forgotten. A source that cannot be read raises, so that nothing is forgotten by mistake.
- What is not read is said, with the reason, in words that a person can act on; it is never silently left out, and one bad file does not stop the others. What a format always loses, such as pictures, is said
  once in `docs/spec.md`.
- Large things stay where they are. The graph has what they are, where they are, and their text.
- No model where structure will do.

## 5. Tests

In `test/`, as the part you follow has them. For a source or a kind of file, at least:

1. what it reads, by values and not only by counts, from a small sample made in the test;
2. again: nothing is new; and something changed: only that is;
3. broken, empty, locked, too large, and not what its name says: each with its reason;
4. in the graph: `load/3` of `test/test_helper.exs`, then what a question finds.

A sample that you wrote yourself shows only that you agree with yourself: try one that another program made, whatever made it, keep it small in `test/fixtures`, and say
if you had none. Nobody's real papers or mails go in the repository.

    mix deps.get                               # once
    mix format && MIX_ENV=test mix compile --warnings-as-errors
    ./test.sh test/YOURS_test.exs
    ./test.sh                                  # all of it, before a commit; GRAPHBOARD_PORT=8141 when 8120 is taken
    ./test.sh test/YOURS_test.exs --repeat-until-failure 40   # when it waits, or runs beside something

## 6. Say it

- `docs/spec.md`: what it reads, what is lost, and what is not read. The README only when somebody would look for it there.
- `catalog/parts.yaml`: a source is a `Component` that `providesApis: [source]`; a kind of file is a word more in `source-folder`, and its tests in the API `source`. When Morphogen judges the change it refuses one that touches the map, so then leave the map
  to a change of its own and say so.
- One pull request, which says what was tried and what was not. The owner merges.
