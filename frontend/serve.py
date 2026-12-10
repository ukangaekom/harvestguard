#!/usr/bin/env python3
"""Serve only the frontend and public deployment manifests."""

from __future__ import annotations

import argparse
import shutil
import tempfile
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FRONTEND = ROOT / "frontend"
DEPLOYMENTS = ROOT / "deployments"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=4173)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="harvestguard-frontend-") as site:
        site_root = Path(site)
        frontend_root = site_root / "frontend"
        frontend_root.mkdir()
        for name in ("index.html", "app.js", "styles.css"):
            shutil.copy2(FRONTEND / name, frontend_root / name)

        deployments_root = site_root / "deployments"
        if DEPLOYMENTS.is_dir():
            deployments_root.mkdir()
            for manifest in DEPLOYMENTS.glob("*.json"):
                shutil.copy2(manifest, deployments_root / manifest.name)

        handler = lambda *handler_args, **handler_kwargs: SimpleHTTPRequestHandler(
            *handler_args, directory=str(site_root), **handler_kwargs
        )
        server = ThreadingHTTPServer(("127.0.0.1", args.port), handler)
        print(f"HarvestGuard frontend: http://127.0.0.1:{args.port}/frontend/", flush=True)
        print("Serving only frontend files and deployment manifests.", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            server.server_close()


if __name__ == "__main__":
    main()
