# Graphboard

A graph on Postgres with an Elixir server and a live page. Read `README.md`, then `docs/spec.md`: what each interface promises, and
what is not planned.

- **Rules live in Postgres** (`priv/sql/`): access, that a link's ends exist, the change log. Reach it only through `Graphboard.DB.as/2`,
  as the one who asks. `DB.system/2` is for signing in, the change stream, pgGraph's index and running the steps (`005_steps.sql`), as the
  login `graphboard_server`: what else it needs is granted to it in `priv/sql`, and `test/sign_in_test.exs` says what it must not reach.
- A file of `priv/sql` that has been released is never edited: add the next number.
- What reacts to changes is a step (`docs/steps.md`): a URL, or a module with the behaviour `Graphboard.Step` and a line in `built_in/0`. It
  must be safe to repeat. What reads from outside is a source: a module with `Graphboard.Source` and a line in `Graphboard.Load`. The skill
  `add-a-module` says how to add either.
- A new way to read is added to `seen/3` in `test/access_test.exs`, which tries them all as somebody who may not.
- Things and links are of kinds in `graphboard.term`; a kind has the published term it means as its `iri`.
- What a source states is `confirmed`; what is found in text is `provisional`.
- Cheapest first: structure, known names, a parser and small models, the decision model, and a language model last.
- `./test.sh` before a commit (a container, some seconds); after a change to anything that waits or runs at the same time,
  `./test.sh --repeat-until-failure 40`. `./test.sh cognee` for `graphboard_cognee/`, which is Python because Cognee is.
- Keep `catalog/parts.yaml` in step with the parts. Changes go by pull request.
