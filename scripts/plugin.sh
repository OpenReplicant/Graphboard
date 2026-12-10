#!/bin/sh
# Start graphboard's plugin parts on one memory board: scripts/plugin.sh mcp | hook session | hook prompt
# The board is $GRAPHBOARD_ROOT/memory (default ~/.graphboard/memory), made on first use with approve: add.
here="$(cd "$(dirname "$0")/.." && pwd)"
root="${GRAPHBOARD_ROOT:-$HOME/.graphboard}"
export UV_OFFLINE=1
board="$("$here/graphboard.py" memory "$root")" || exit 1
case "$1" in
  mcp)  exec uv run --offline --quiet --script "$here/mcp_server.py" "$board" ;;
  hook) exec "$here/graphboard.py" hook "$2" "$board" ;;
  *)    echo "usage: plugin.sh mcp | hook session|prompt" >&2; exit 2 ;;
esac
