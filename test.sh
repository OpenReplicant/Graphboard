#!/bin/sh
# The tests, offline, from the local package cache.
cd "$(dirname "$0")" && exec uv run --offline --no-project --python 3.12 --with pyyaml --with networkx==3.7 --with rdflib==7.6.0 --with mcp==2.3.0 ${GRAPHBOARD_PG:+--with psycopg[binary]} python -m unittest -q test_graphboard "$@"
