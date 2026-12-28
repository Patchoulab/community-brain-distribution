# community-brain-distribution

A self-host Tier B distribution of the Community Brain retrieval system: search and ask questions over a curated coaching-call corpus on your own machine.

## What this is

- A Docker Compose stack: a retrieval-server (LanceDB-backed search API) + Open WebUI (chat UI).
- A pre-built corpus blob downloaded from this repo's GitHub Releases.
- A filter for Open WebUI that injects retrieval results into your chat.

Recipients run everything locally. No data leaves your machine.

## Quick start

1. Read [`INSTALL.md`](./INSTALL.md).
2. If you use an AI coding assistant (Claude Code, Codex, Cursor, etc.), point it at `INSTALL.md` and say "follow this on my machine."

## Updating an existing installation

Open WebUI is pinned to [v0.14.3](https://github.com/open-webui/open-webui/releases/tag/v0.14.3). Before updating from v0.6.43, add `WEBUI_ADMIN_EMAIL` and `WEBUI_ADMIN_PASSWORD` to your existing `.env`, using your own email and a unique password. On a populated volume, Open WebUI keeps the existing accounts. From this repository's directory, stop the stack and back up its data volume:

```bash
docker compose stop
VOLUME=$(docker compose config --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["volumes"]["open-webui-data"]["name"])')
docker volume inspect "$VOLUME" >/dev/null
docker run --rm -v "$VOLUME:/data:ro" -v "$PWD:/backup" alpine:3.22 tar -czf /backup/open-webui-before-upgrade.tar.gz -C /data .
```

Check that `open-webui-before-upgrade.tar.gz` exists and has a nonzero size.

Start the pinned update with one command:

```bash
docker compose up -d --pull always
```

Sign in at `http://127.0.0.1:3000` and check a saved chat and your settings. Database migrations may prevent the previous image from reading the updated volume. To revert, stop the stack, preserve the migrated volume separately, create a fresh volume with the same name, and extract `open-webui-before-upgrade.tar.gz` into it. Restore the previous `docker-compose.yml` image pin, then start the stack. Do not point v0.6.43 at the migrated volume. Keep the backup until you have verified the update. See the [vendor's update guide](https://docs.openwebui.com/getting-started/updating/) for migration and rollback details.

## Operator

This repo is the cooked-product face of Community Brain (`Patchoulab/community-brain`, private). Source code, the Python package and the corpus build live there; corpus releases are published here.

## License

[TBD by operator — replace this section with chosen license terms.]
