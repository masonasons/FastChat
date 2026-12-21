"""A local Brynify account server for testing FastChat's remote sessions.

Runs the server from a Brynify source checkout (the BrynifyFramework repository) with a fresh data folder: an
account `tess` (password `password-tess`), an open project `fastchat` and an app key for it. It writes what clients
need to know to a JSON file, then serves until stopped.

    python tests/brynify_local.py --src PATH_TO_BRYNIFY --data DATA_DIR [--port 8751] [--info info.json]

The Python running it needs the server's dependencies (fastapi, uvicorn, python-multipart, jinja2, cryptography).
Point FastChat at it with FASTCHAT_BRYNIFY_URL=http://127.0.0.1:PORT and FASTCHAT_BRYNIFY_KEY=<the app key>.
"""

import argparse
import json
import os
import sys


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True, help="the Brynify source folder (with the brynify package in it)")
    ap.add_argument("--data", required=True, help="a data folder for this server (created; best empty)")
    ap.add_argument("--port", type=int, default=8751)
    ap.add_argument("--info", default="", help="where to write {url, key, username, password} (JSON)")
    args = ap.parse_args()

    sys.path.insert(0, os.path.abspath(args.src))
    import uvicorn
    from brynify import accounts, projects
    from brynify.app import create_app
    from brynify.config import load_settings
    from brynify.db import connect
    from brynify.util import PERMISSIONS

    os.makedirs(args.data, exist_ok=True)
    settings = load_settings(args.data)
    app = create_app(settings)
    conn = connect(settings.db_path)
    owner = accounts.get_user_by_name(conn, "owner") if hasattr(accounts, "get_user_by_name") else None
    try:
        owner = owner or accounts.create_user(conn, "owner", "password-owner", permissions=list(PERMISSIONS))
        accounts.create_user(conn, "tess", "password-tess")
        accounts.create_user(conn, "other", "password-other")
    except Exception:
        pass  # already there (the same data folder again)
    project = None
    for p in conn.execute("SELECT * FROM projects WHERE slug = 'fastchat'").fetchall():
        project = p
    if project is None:
        owner = conn.execute("SELECT * FROM users WHERE username = 'owner'").fetchone()
        project = projects.create_project(conn, owner, "FastChat", "fastchat")
    key = projects.create_game_key(conn, project["id"], "tests")["key"]
    conn.close()

    url = f"http://127.0.0.1:{args.port}"
    info = {"url": url, "key": key, "username": "tess", "password": "password-tess"}
    if args.info:
        with open(args.info, "w", encoding="utf-8") as f:
            json.dump(info, f)
    print(json.dumps(info), flush=True)
    uvicorn.run(app, host="127.0.0.1", port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
