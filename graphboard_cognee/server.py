"""Cognee's API server, with graphboard's plugins. Run it from Cognee's own environment, in a folder whose .env is
Cognee's (Cognee reads a .env from the working folder or any folder above it):

    python -m graphboard_cognee.server [--host 127.0.0.1] [--port 8096] [--extractor nuextract] [--cascode URL]

--extractor nuextract (or GRAPHBOARD_EXTRACTOR=nuextract) puts extractor.extract in Cognee's graph step; without it,
Cognee's own extractor runs. --cascode URL (or CASCODE_URL) puts each extracted edge to Cascode's fact check
(factcheck.py); without it, every edge the extractor keeps is stored. The added route:

    POST /graphboard/v1/index {"dataset": NAME}    chunk and embed what /api/v1/add put in NAME; no model call.
        A board's items are a graph already, so recall needs them searchable, not extracted again.
    GET /graphboard/v1/boards/{name}               the board kept in dataset NAME, as YAML (board.py)
    PUT /graphboard/v1/boards/{name} {"text": ...} replace it: items become nodes, links edges

Cognee has no plugin loader, so the plugins are put in place here, before the app serves (S-247)."""
import argparse
import os
import socket


def routes(app):
    """Add graphboard's routes to Cognee's app."""
    from fastapi import APIRouter, Depends
    from pydantic import BaseModel

    from cognee.api.v1.cognify.cognify import get_indexing_tasks
    from cognee.modules.run_custom_pipeline.run_custom_pipeline import run_custom_pipeline
    from cognee.modules.users.methods import get_authenticated_user

    class Index(BaseModel):
        dataset: str

    router = APIRouter()

    @router.post("/index")
    async def index(body: Index, user=Depends(get_authenticated_user)):
        await run_custom_pipeline(tasks=await get_indexing_tasks(), dataset=body.dataset, user=user,
                                  pipeline_name="indexing_pipeline", skip_connection_test=True)
        return {"dataset": body.dataset, "indexed": True}

    from . import board
    board.routes(router, get_authenticated_user)
    app.include_router(router, prefix="/graphboard/v1", tags=["graphboard"])
    return app


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=8096)
    p.add_argument("--extractor", choices=["cognee", "nuextract"], default=os.environ.get("GRAPHBOARD_EXTRACTOR", "cognee"))
    p.add_argument("--cascode", default=os.environ.get("CASCODE_URL", ""), metavar="URL",
                   help="Cascode's decision service with skills/factcheck (off when empty)")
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
    routes(app)
    # Bound before serving, as Cognee's own start_api_server does: a second server on the port fails at once.
    sock = socket.create_server((a.host, a.port), reuse_port=False)
    uvicorn.Server(uvicorn.Config(app, host=a.host, port=a.port)).run(sockets=[sock])


if __name__ == "__main__":
    main()
