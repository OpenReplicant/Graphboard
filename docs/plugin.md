# The plugin for agent harnesses

[`plugin/`](../plugin) follows [Agent Plugins 1.1](https://agent-plugins.org/specification), an open standard: a harness that supports it loads the folder as it is.
It needs `sh`, `curl` and `jq`, and Graphboard running somewhere.

| Part | Does |
| --- | --- |
| `mcp.json` | Graphboard's tools, through `run/graphboard-mcp`, which passes them on over HTTP with your key |
| `hooks.json` | at the start of a session, says that there is a memory; with each request, adds up to four passages that may bear on it |
| `skills/use-as-memory` | look first, write what a later session will need, correct what was wrong |
| `skills/build-knowledge` | read material thoroughly into a board, until the graph answers its questions |

## Set it up

Add an agent under `People and access` on the page, give it its boards, and put its key in `~/.config/graphboard/config`, for your eyes only (`chmod 600`):

    url=http://127.0.0.1:8120
    key=THE KEY
    boards=projects,notes
    recall=off

The last two may be left out: recall by itself only from these boards, or not at all. `GRAPHBOARD_URL`, `GRAPHBOARD_KEY`, `GRAPHBOARD_BOARDS` and `GRAPHBOARD_RECALL` go before the file.

- **A harness with Agent Plugins:** install the folder `plugin/` as it says. Hooks are new in 1.1; one that has only 1.0 may refuse the version.
- **Claude Code:** `claude --plugin-dir plugin`. It reads its own two files, `.claude-plugin/plugin.json` and `hooks/hooks.json`, which start the same programs.
- **Another harness:** the MCP server as in [mcp.md](mcp.md), and the two folders of `skills/` where it looks for skills. With hooks of its own, let it run `run/graphboard-hook`, which takes
  the event as JSON (`hook_event_name`, `prompt`) and answers with `{"additional_context": ...}` or nothing.

## What it does not do

- **Save each exchange by itself.** The standard's hook at the end of an answer is not given the answer. The agent is asked to write down what matters, with `remember`.
- **Tell of changes as they come.** For that connect to `/mcp` itself.
- Recall never stands in the way: when Graphboard is away or takes longer than 5 seconds, the request goes on without it.
