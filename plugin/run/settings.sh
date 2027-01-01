# Read by the two programs here. Where Graphboard is and who asks: from the environment, or else from the first of these files that is there,
# with lines such as `key=...`: $PLUGIN_DATA/config, ~/.config/graphboard/config. It is read as text and never run.
file=
for f in "${PLUGIN_DATA:-/nonexistent}/config" "${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/graphboard/config"; do
  if [ -r "$f" ]; then file=$f; break; fi
done
setting() { [ -z "$file" ] || sed -n "s/^$1=//p" "$file" | head -n 1; }
url=${GRAPHBOARD_URL:-$(setting url)}; url=${url:-http://127.0.0.1:8120}; url=${url%/}
key=${GRAPHBOARD_KEY:-$(setting key)}
# `boards`: names with commas between, to recall from only these. `recall=off`: nothing is recalled by itself
boards=${GRAPHBOARD_BOARDS:-$(setting boards)}
recall=${GRAPHBOARD_RECALL:-$(setting recall)}

# post PATH SECONDS [VERSION]: sends what comes in. The key goes to curl on a descriptor, so that no list of processes shows it
post() {
  curl -sS --max-time "$2" -K /dev/fd/3 -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' \
    ${3:+-H "mcp-protocol-version: $3"} --data-binary @- "$url$1" 3<<END
header = "Authorization: Bearer $key"
END
}
