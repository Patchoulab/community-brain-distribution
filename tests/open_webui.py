"""Open WebUI's API, as the other scripts here use it. Prints no transcript text:
CI logs are public.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

BASE = os.environ.get("OPEN_WEBUI_URL", "http://127.0.0.1:3000")
ACCOUNT = {"email": "ci@example.invalid", "password": "not-a-secret"}
FILTER = "/api/v1/functions/id/community_brain"
token = ""


def call(path: str, body: dict | None = None):
    request = urllib.request.Request(
        BASE + path,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"ERROR: {path}: HTTP {error.code}: {error.read(500)!r}")


def sign_up() -> None:
    """Create the first account, which is the administrator."""
    global token
    token = call("/api/v1/auths/signup", {"name": "ci", **ACCOUNT})["token"]


def sign_in() -> None:
    global token
    token = call("/api/v1/auths/signin", ACCOUNT)["token"]


def ask(model: str = "echo:latest") -> str:
    """Ask a question, and fail unless the filter added sources to the prompt.

    mock_ollama.py answers with the prompt it received, so the answer shows
    what Open WebUI and the filter sent to the model.
    """
    models = [m["id"] for m in call("/api/models")["data"]]
    if model not in models:
        sys.exit(f"ERROR: Open WebUI does not list {model}: {models}")
    answer = call(
        "/api/chat/completions",
        {
            "model": model,
            "messages": [{"role": "user", "content": "What was said about pricing?"}],
            "stream": False,
        },
    )["choices"][0]["message"]["content"]
    for expected in ("[corpus summary: of the 5 retrieved chunks", "[SOURCE 5 — chunk_id: "):
        if expected not in answer:
            sys.exit(f"ERROR: the filter did not add {expected!r} to the prompt")
    return answer
