"""Seed and verify a disposable Open WebUI volume through its public API."""
import json
import os
import pathlib
import sys
import urllib.request

base = "http://127.0.0.1:13043"
marker = pathlib.Path(sys.argv[2])


def call(path, data=None, token=""):
    request = urllib.request.Request(
        base + path,
        data=None if data is None else json.dumps(data).encode(),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


password = os.environ["UPGRADE_TEST_PASSWORD"]
owner = {"email": "owner@example.invalid", "password": password}
second = {"email": "second@example.invalid", "password": password}

if sys.argv[1] == "seed":
    token = call("/api/v1/auths/signup", {**owner, "name": "Owner"})["token"]
    call("/api/v1/auths/add", {**second, "name": "Second", "role": "user"}, token)
    call("/api/v1/users/user/settings/update", {"ui": {"theme": "dark"}}, token)
    chat = call("/api/v1/chats/new", {"chat": {
        "title": "Synthetic upgrade chat", "models": [],
        "messages": [{"id": "synthetic-message", "role": "user", "content": "Synthetic upgrade message"}],
    }}, token)
    marker.write_text(chat["id"])
    print("ok: seeded two synthetic accounts, a chat and settings")
else:
    token = call("/api/v1/auths/signin", owner)["token"]
    assert call("/api/v1/auths/signin", second)["email"] == second["email"]
    assert call("/api/v1/users/user/settings", token=token)["ui"]["theme"] == "dark"
    chat = call(f"/api/v1/chats/{marker.read_text()}", token=token)
    assert chat["title"] == "Synthetic upgrade chat"
    assert "Synthetic upgrade message" in json.dumps(chat["chat"])
    assert len(call("/api/v1/users/all", token=token)["users"]) == 2
    print("ok: both accounts, the saved chat and settings survived the upgrade")
