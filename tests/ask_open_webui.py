"""INSTALL.md step 8 through Open WebUI's API. Usage: ask_open_webui.py FILTER

Creates the first (admin) account, imports and enables the filter, then asks a
question. The filter keeps its default retrieval_url, as step 8d says.
"""
from __future__ import annotations

import pathlib
import sys

from open_webui import FILTER, ask, call, sign_up

sign_up()
call(
    "/api/v1/functions/create",
    {
        "id": "community_brain",
        "name": "Community Brain",
        "content": pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"),
        "meta": {"description": "Community Brain"},
    },
)
call(f"{FILTER}/toggle", {})
call(f"{FILTER}/toggle/global", {})
# min_score 0: the mock's zero vectors score 0 against every chunk.
call(f"{FILTER}/valves/update", {"min_score": 0})
saved = call(f"{FILTER}/valves")
if saved != {"min_score": 0}:
    sys.exit(f"ERROR: Open WebUI saved more than min_score: {saved}")
address = call(f"{FILTER}/valves/spec")["properties"]["retrieval_url"]["default"]

ask()
print(f"ok: the filter gave the model 5 sources from the corpus, using its default {address}")
