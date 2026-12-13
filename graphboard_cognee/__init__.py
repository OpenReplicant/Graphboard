"""graphboard's plugins for Cognee, the memory engine (S-246). They run inside Cognee's process; graphboard's core never
imports this package or Cognee, and reaches Cognee over HTTP only (recall.py).

    extractor.py   NuExtract 2.0 on llama.cpp in Cognee's graph-extraction step, under graphboard's quote rule
    server.py      Cognee's API server with the extractor installed (if asked) and an index-only route

Start it from Cognee's environment:  python -m graphboard_cognee.server --port 8096
"""
