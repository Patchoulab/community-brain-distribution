"""Check the rendered install configuration without printing its secrets."""
import json
import pathlib
import subprocess
import sys

root = pathlib.Path(sys.argv[1])
result = subprocess.run(
    ["docker", "compose", "config", "--format", "json"],
    cwd=root, capture_output=True, text=True, check=True,
)
services = json.loads(result.stdout)["services"]
webui = services["open-webui"]
assert webui["image"] == (
    "ghcr.io/open-webui/open-webui:v0.14.3@sha256:"
    "49abb55aed2a250949a39c37078a997b8ab3df6a4dee1affc3e52f706349d076"
)
assert webui["environment"]["CORS_ALLOW_ORIGIN"] == "http://127.0.0.1:3000"
assert webui["environment"]["WEBUI_URL"] == "http://127.0.0.1:3000"
assert webui["environment"]["FORWARDED_ALLOW_IPS"] == "127.0.0.1"
assert webui["environment"]["WEBUI_ADMIN_EMAIL"]
assert webui["environment"]["WEBUI_ADMIN_PASSWORD"]
for name, port in (("open-webui", 3000), ("retrieval-server", 8999)):
    published = services[name]["ports"]
    assert len(published) == 1
    assert published[0]["host_ip"] == "127.0.0.1"
    assert int(published[0]["published"]) == port
print("ok: pinned version, local ports, initial admin, and local origin")
