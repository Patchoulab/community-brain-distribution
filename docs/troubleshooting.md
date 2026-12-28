# Troubleshooting

Issues are grouped by which install step they typically surface in.

## Step 1: Docker / Ollama install

**"docker: command not found"**
Install Docker Desktop (Mac/Win) or `curl -fsSL https://get.docker.com | sh` (Linux). Add yourself to the `docker` group on Linux and log out/in.

**"docker compose: 'compose' is not a docker command"**
You have legacy `docker-compose` v1. Install Docker Desktop or the v2 plugin: `sudo apt install docker-compose-plugin`.

**Ollama installed but `ollama list` returns nothing**
Ollama service isn't running. macOS: open the Ollama app. Linux: `ollama serve` in a separate terminal. Then re-run `ollama pull nomic-embed-text`.

## Step 6: Corpus download

**"gh: command not found"**
Install GitHub CLI: `brew install gh` (Mac), `sudo apt install gh` (Linux/WSL).

**"To get started with GitHub CLI, please run: gh auth login"**
`gh` needs a login even for public downloads. Any GitHub account works.

**"release not found"**
`CORPUS_VERSION` (set in your environment to pin a release) doesn't match a published release. Unset it to take the latest, or pick a tag from the repository's Releases page.

**SHA-256 mismatch**
The downloaded tarball doesn't match the expected hash. Re-run `./download-corpus.sh` — likely a transient download corruption. If it persists, file an issue.

## Step 7: Stack startup

**"WEBUI_SECRET_KEY must be set in .env"**
You missed Step 5. `openssl rand -hex 32`, paste into `.env`.

**retrieval-server exits with "CorpusInvalidError"**
The corpus is missing the FTS index. Re-run `./download-corpus.sh`. If it still fails, file an issue with the docker logs output: `docker compose logs retrieval-server`.

**retrieval-server starts but `/health` is unreachable**
Check ports aren't taken: `lsof -iTCP:8999 -sTCP:LISTEN`. If a stale process holds the port, kill it.

**Port 8999 answers with error 400: "This server does not answer to this host name"**
Since version 1.2.0, the retrieval server only answers to `localhost`, `127.0.0.1`, `retrieval-server` and `host.docker.internal`. Use one of those, or add your own name (or your computer's network address) in `.env`, then run `docker compose up -d`:

```
RETRIEVAL_ALLOWED_HOSTS=localhost,127.0.0.1,retrieval-server,host.docker.internal,brain.example.com
```

Your list replaces the default, so keep the first four: Open WebUI and `./verify-install.sh` use them. `docker compose logs retrieval-server` shows the name that was refused.

**retrieval-server keeps restarting, and its log says "use host names only"**
`RETRIEVAL_ALLOWED_HOSTS` in `.env` has an `http://` or a port in it. Write names only, separated by commas, then run `docker compose up -d`.

**`/health.embedding_model` doesn't match manifest**
Your `.env` has a `COMMUNITY_BRAIN_EMBED_MODEL` override that disagrees with the corpus's embedding model. Comment out the override (or set it to match the manifest's value).

**`/query` failed, but everything else passes**
The retrieval server can't reach Ollama. On Linux, Ollama listens on `127.0.0.1` only by default, which containers can't reach: see the Linux part of INSTALL.md step 1.

## Step 8: Open WebUI configuration

**Every answer says the retrieval service is unavailable**
If `/query` passes in `./verify-install.sh --step 7`, look at the filter's `retrieval_url` (INSTALL.md step 8d). Older filters default to `http://host.docker.internal:8999/query`, which doesn't work with Docker on Linux. Set it to `http://retrieval-server:8999/query`, or replace the filter's code with the current one (end of INSTALL.md step 8c). If you set `RETRIEVAL_ALLOWED_HOSTS` in `.env`, the name in `retrieval_url` must be in that list.

**The community-brain filter doesn't appear after you save it**
Refresh the page. Then re-check Settings → Functions; the filter should be in the list with a toggle.

**Filter is uploaded but responses don't show `[corpus summary: ...]` header**
The filter isn't attached to the active model. In Settings → Functions, switch the filter on, then switch on **Global** in its **More** menu. Or attach it to the community-brain model (Workspace → Models → community-brain → Filters).

**Inference connection missing in Settings → Connections**
Your `.env` block for the chosen mode wasn't uncommented when Open WebUI first started. It reads those values only then, so add the connection on that page.

**The page loads, but chats hang or never show an answer**
You probably open Open WebUI at another address than `http://127.0.0.1:3000` or `http://localhost:3000`, and `docker compose logs open-webui` says "is not an accepted origin". Add your address to `CORS_ALLOW_ORIGIN` in `.env` (see `.env.example`), then `docker compose up -d`.

## Upgrading

**Open WebUI doesn't answer right after an upgrade**
It converts its database first, which can take a few minutes. Follow it with `docker compose logs -f open-webui`.

**Open WebUI looks broken after an upgrade**
Your browser still has the old version's files. Reload with Ctrl+F5 (Mac: Cmd+Shift+R).

**Git pull conflicts on `docker-compose.yml`**
You edited `docker-compose.yml` locally — possibly to expose a port to LAN, change OWUI version, etc. The release pipeline assumes the file is unmodified. Resolve by stashing your changes, pulling, and re-applying. If you opened port 8999 to your network, also add the name or address you use to `RETRIEVAL_ALLOWED_HOSTS` (see step 7 above). If you want a permanent customization, document it in your own fork or in a side note.
