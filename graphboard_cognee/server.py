"""Cognee's API server, with graphboard's plugins. Run it from Cognee's own environment, in a folder whose .env is
Cognee's (Cognee reads a .env from the working folder or any folder above it):

    python -m graphboard_cognee.server [--host 127.0.0.1] [--port 8096] [--extractor nuextract] [--cascode URL]
        [--follow-ups FILE]

--extractor nuextract (or GRAPHBOARD_EXTRACTOR=nuextract) puts extractor.extract in Cognee's graph step; without it,
Cognee's own extractor runs. --cascode URL (or CASCODE_URL) puts each extracted edge to Cascode's fact check
(factcheck.py); without it, every edge the extractor keeps is stored. --follow-ups FILE (or GRAPHBOARD_FOLLOW_UPS)
runs the commands FILE lists after the graph writes they ask for (follow_ups.py). The added routes, under /graphboard/v1, keep
each board in its own dataset: the board, its items as nodes and links as edges, and the rest of its state (board.py's
routes() lists them); and the catalog of ontologies in one dataset (ontologies.py).

Cognee has no plugin loader, so the plugins are put in place here, before the app serves (S-247)."""
import argparse
import os
import socket


def routes(app):
    """Add graphboard's routes to Cognee's app."""
    from fastapi import APIRouter
    from cognee.modules.users.methods import get_authenticated_user

    router = APIRouter()

    from . import board
    board.routes(router, get_authenticated_user)
    from . import ontologies
    ontologies.routes(router, get_authenticated_user)
    app.include_router(router, prefix="/graphboard/v1", tags=["graphboard"])
    return app


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=8096)
    p.add_argument("--extractor", choices=["cognee", "nuextract"], default=os.environ.get("GRAPHBOARD_EXTRACTOR", "cognee"))
    p.add_argument("--cascode", default=os.environ.get("CASCODE_URL", ""), metavar="URL",
                   help="Cascode's decision service with skills/factcheck (off when empty)")
    p.add_argument("--follow-ups", default=os.environ.get("GRAPHBOARD_FOLLOW_UPS", ""), metavar="FILE",
                   help="commands to run after graph writes (follow_ups.py; off when empty)")
    a = p.parse_args(argv)
    if a.extractor == "nuextract":
        from . import extractor
        extractor.install()
    if a.cascode:
        from . import factcheck
        factcheck.URL = a.cascode.rstrip("/")
        factcheck.install()
    import uvicorn
    from cognee.api.client import app
    if a.follow_ups:
        from . import follow_ups
        follow_ups.install(a.follow_ups)
    routes(app)
    # Bound before serving, as Cognee's own start_api_server does: a second server on the port fails at once.
    sock = socket.create_server((a.host, a.port), reuse_port=False)
    uvicorn.Server(uvicorn.Config(app, host=a.host, port=a.port)).run(sockets=[sock])


if __name__ == "__main__":
    main()
