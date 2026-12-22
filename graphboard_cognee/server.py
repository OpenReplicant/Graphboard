"""Cognee's API server with the extractor in its graph step. Run it from Cognee's own environment, in a folder whose .env
is Cognee's (Cognee reads a .env from the working folder or any folder above it):

    python -m graphboard_cognee.server [--host 127.0.0.1] [--port 8096] [--extractor nuextract]

Without --extractor nuextract, Cognee's own extractor runs, which asks its LLM. Cognee has no plugin loader, so the
extractor is put in place here, before the app serves (Substrate S-247)."""
import argparse
import socket


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=8096)
    p.add_argument("--extractor", choices=["cognee", "nuextract"], default="cognee")
    a = p.parse_args(argv)
    if a.extractor == "nuextract":
        from . import extractor
        extractor.install()
    import uvicorn
    from cognee.api.client import app
    # Bound before serving, as Cognee's own start_api_server does: a second server on the port fails at once.
    sock = socket.create_server((a.host, a.port), reuse_port=False)
    uvicorn.Server(uvicorn.Config(app, host=a.host, port=a.port)).run(sockets=[sock])


if __name__ == "__main__":
    main()
