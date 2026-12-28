"""INSTALL.md step 8 through Open WebUI's API. Usage: ask_open_webui.py FILTER

Creates the first (admin) account, imports and enables the filter, then asks a
question. The filter keeps its default retrieval_url, as step 8d says.
mock_ollama.py answers with the prompt it received, so the answer shows whether
the filter added sources.
Prints no transcript text: CI logs are public.
"""
from __future__ import annotations

import json
import pathlib
import sys
import urllib.error
import urllib.request

BASE = "http://127.0.0.1:3000"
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


token = call(
    "/api/v1/auths/signin",
    {"email": "owner@example.invalid", "password": pathlib.Path(".env").read_text().split("WEBUI_ADMIN_PASSWORD=", 1)[1].splitlines()[0]},
)["token"]

function = "/api/v1/functions/id/community_brain"
call(
    "/api/v1/functions/create",
    {
        "id": "community_brain",
        "name": "Community Brain",
        "content": pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"),
        "meta": {"description": "Community Brain"},
    },
)
call(f"{function}/toggle", {})
call(f"{function}/toggle/global", {})
# min_score 0: the mock's zero vectors score 0 against every chunk.
call(f"{function}/valves/update", {"min_score": 0})
saved = call(f"{function}/valves")
if saved != {"min_score": 0}:
    sys.exit(f"ERROR: Open WebUI saved more than min_score: {saved}")
address = call(f"{function}/valves/spec")["properties"]["retrieval_url"]["default"]

models = [model["id"] for model in call("/api/models")["data"]]
if "echo:latest" not in models:
    sys.exit(f"ERROR: Open WebUI does not list Ollama's models: {models}")
answer = call(
    "/api/chat/completions",
    {
        "model": "echo:latest",
        "messages": [{"role": "user", "content": "What was said about pricing?"}],
        "stream": False,
    },
)["choices"][0]["message"]["content"]

for expected in ("[corpus summary: of the 5 retrieved chunks", "[SOURCE 5 — chunk_id: "):
    if expected not in answer:
        sys.exit(f"ERROR: the filter did not add {expected!r} to the prompt")
print(f"ok: the filter gave the model 5 sources from the corpus, using its default {address}")
