#!/bin/sh
# The tests, offline, from the local package cache.
cd "$(dirname "$0")" && exec uv run --offline --no-project --python 3.12 --with httpx==0.29.0 python -m unittest -q test_extractor "$@"
