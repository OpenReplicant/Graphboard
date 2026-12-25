#!/bin/sh
# The tests of the Elixir build, against a database of their own in a container; arguments go to `mix test`.
# ./test.sh cognee runs those of the extractor for Cognee, ./test.sh connect those of the connector (connect/), in its image and without a network.
set -e
cd "$(dirname "$0")"
if [ "$1" = cognee ]; then
  shift
  exec uv run --offline --no-project --python 3.12 --with httpx==0.29.0 python -m unittest -q test_extractor "$@"
fi
run=${CONTAINER_ENGINE:-podman}
# podman keeps a HEALTHCHECK only in Docker's format of an image
format=; if [ "$run" = podman ]; then format="--format docker"; fi
if [ "$1" = connect ]; then
  $run build -q $format -t localhost/graphboard-connect:dev -f connect/Containerfile connect >/dev/null
  exec $run run --rm --network none -v "$PWD/connect/test_connect.py:/app/test_connect.py:ro" --entrypoint python localhost/graphboard-connect:dev -W ignore -m unittest test_connect
fi
$run build -q -t localhost/graphboard-db:dev -f db/Containerfile db >/dev/null
db=$($run run -d --rm --stop-timeout 0 -e POSTGRES_PASSWORD=test -p 127.0.0.1::5432 localhost/graphboard-db:dev)
trap '$run rm -f -v "$db" >/dev/null' EXIT   # -v: with the volume its data is in
port=$($run port "$db" 5432 | sed 's/.*://')
# it restarts once while it sets itself up; over TCP it answers only after that
until $run exec "$db" pg_isready -q -h 127.0.0.1 -U postgres; do sleep 0.3; done
GRAPHBOARD_DATABASE_URL=postgres://postgres:test@127.0.0.1:$port/postgres GRAPHBOARD_OWNER_KEY=$(head -c 24 /dev/urandom | base64) \
  GRAPHBOARD_PORT=${GRAPHBOARD_PORT:-8129} MIX_ENV=test mix test "$@"
