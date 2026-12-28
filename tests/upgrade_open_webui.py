"""Does a user's data survive an upgrade? Usage: upgrade_open_webui.py save|check

`save` runs on the old version after ask_open_webui.py. It adds a chat, a
setting and the custom model of INSTALL.md step 8b. `check` signs in again on
the new version, looks for all of them, and asks the custom model a question.
"""
from __future__ import annotations

import sys

from open_webui import FILTER, ask, call, sign_in

QUESTION = {
    "id": "q",
    "parentId": None,
    "childrenIds": ["a"],
    "role": "user",
    "content": "A question from before the upgrade",
    "timestamp": 1,
    "models": ["echo:latest"],
}
ANSWER = {
    "id": "a",
    "parentId": "q",
    "childrenIds": [],
    "role": "assistant",
    "content": "An answer from before the upgrade",
    "timestamp": 2,
    "model": "echo:latest",
    "done": True,
}
CHAT = {
    "title": "A chat from before the upgrade",
    "models": ["echo:latest"],
    "messages": [QUESTION, ANSWER],
    "history": {"messages": {"q": QUESTION, "a": ANSWER}, "currentId": "a"},
}
BANNER = {
    "id": "ci",
    "type": "info",
    "title": "",
    "content": "A setting from before the upgrade",
    "dismissible": True,
    "timestamp": 1,
}
SYSTEM_PROMPT = "A system prompt from before the upgrade"
MODEL = {
    "id": "community-brain",
    "base_model_id": "echo:latest",
    "name": "community-brain",
    "meta": {},
    "params": {"system": SYSTEM_PROMPT},
}


def save() -> None:
    call("/api/v1/chats/new", {"chat": CHAT})
    call("/api/v1/configs/banners", {"banners": [BANNER]})
    call("/api/v1/models/create", MODEL)


def check() -> None:
    print("ok: the account can sign in")

    chats = [c["id"] for c in call("/api/v1/chats/") if c["title"] == CHAT["title"]]
    if len(chats) != 1:
        sys.exit(f"ERROR: the chat was there once, now {len(chats)} times")
    messages = call(f"/api/v1/chats/{chats[0]}")["chat"]["history"]["messages"]
    if {i: m["content"] for i, m in messages.items()} != {
        m["id"]: m["content"] for m in (QUESTION, ANSWER)
    }:
        sys.exit(f"ERROR: the chat's messages changed: {messages}")
    print("ok: the chat and its messages are there")

    banners = [b["content"] for b in call("/api/v1/configs/banners")]
    if banners != [BANNER["content"]]:
        sys.exit(f"ERROR: the setting changed: {banners}")
    valves = call(f"{FILTER}/valves")
    if valves != {"min_score": 0}:
        sys.exit(f"ERROR: the filter's settings changed: {valves}")
    print("ok: the setting and the filter's settings are there")


sign_in()
if sys.argv[1] == "save":
    save()
elif sys.argv[1] == "check":
    check()
else:
    sys.exit(__doc__)
if SYSTEM_PROMPT not in ask("community-brain"):
    sys.exit("ERROR: the custom model lost its system prompt")
print("ok: the custom model answers, with sources from the corpus")
