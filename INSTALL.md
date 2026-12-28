# Community Brain — Install Guide

A retrieval interface over a curated coaching-call corpus. Search the calls you were on; ask questions and get cited answers.

**If you use an AI coding assistant** (Claude Code, Codex, Cursor, Gemini CLI, Aider, etc.):
> Open this file in that assistant and say: "Follow this install guide on my machine. Run `./verify-install.sh` between major steps. If a step fails verification, fix it before continuing. Ask me for confirmation before any installs that need sudo or before pasting anything I would need to authorize."

The rest of this doc is written so an agent can drive it. Humans follow the same instructions by hand.

---

## 0. Before You Start

### Hardware
- **Minimum:** 8 GB RAM, ~10 GB free disk (~15 GB while upgrading Open WebUI).
- **For local-LLM mode (Option A in Step 5):** 24+ GB unified memory (Apple Silicon) or a beefy GPU (Linux). Cloud mode skips this requirement.

### Software prerequisites (all platforms)
- `git` — any modern version
- `docker` + `docker compose` v2 — Docker Desktop on Mac/Windows, `docker-ce` on Linux
- `ollama` — native installer on Mac/Linux; inside Ubuntu WSL on Windows
- `curl`, `tar`, `jq`, `openssl` — preinstalled on macOS/Linux; `apt install jq` if missing on WSL/Ubuntu
- `gh` (GitHub CLI) — used by `download-corpus.sh`; run `gh auth login` once (any GitHub account works, but `gh` refuses to download without one)
- SHA-256 tool — `sha256sum` (Linux/WSL) or `shasum -a 256` (macOS); scripts auto-detect

### Windows
Install Docker Desktop with WSL2 backend + Ubuntu, and run every command in this guide from an **Ubuntu WSL2 shell**, not PowerShell or Git Bash. The distribution ships Bash-shaped tooling; native Windows is unsupported in v1.

### Pick your inference mode
- **Option A — Local LLM** (Ollama with gpt-oss:20b). Free to run, requires 24+ GB unified memory.
- **Option B — Cloud LLM** (OpenAI, OpenRouter, Anthropic, Gemini, etc.). You pay per query, no hardware requirement beyond the embedding model.

You can switch between modes later in Open WebUI, under Settings → Connections (Step 8a).

---

## 1. Install Docker + Ollama

### macOS
```bash
# Docker Desktop or OrbStack: download from their websites.
# Then install Ollama:
brew install --cask ollama
# Or: download from https://ollama.com/download
```

Verify:
```bash
docker --version
docker compose version
ollama --version
```

### Linux
```bash
# Docker:
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER
# Log out and back in for group change to take effect.

# Ollama:
curl -fsSL https://ollama.com/install.sh | sh

# On Linux, Ollama listens on 127.0.0.1 only, which containers can't reach.
# Make it listen on all interfaces:
sudo mkdir -p /etc/systemd/system/ollama.service.d
printf '[Service]\nEnvironment="OLLAMA_HOST=0.0.0.0:11434"\n' | sudo tee /etc/systemd/system/ollama.service.d/override.conf
sudo systemctl daemon-reload && sudo systemctl restart ollama
```

Ollama has no password, and this also opens port 11434 to your local network. Block that port in your firewall if you don't trust the network.

### Windows (inside Ubuntu WSL2)
```bash
# Docker Desktop is installed on Windows side. Ollama goes inside WSL:
curl -fsSL https://ollama.com/install.sh | sh
```

Verify (in WSL Ubuntu shell):
```bash
docker --version
docker compose version
ollama --version
```

**Verify:** `./verify-install.sh --step 1` (after Step 4 makes the script available).

---

## 2. Pull the embedding model

```bash
ollama pull nomic-embed-text
```

This is ~250 MB and runs CPU-only. Required regardless of which inference mode you pick — query-time embeddings must match the corpus's pre-built vectors.

Verify:
```bash
ollama list | grep nomic-embed-text
```

---

## 3. (Optional, local-LLM mode only) Pull the chat model

Skip this step if you're using Option B (cloud LLM) in Step 5.

```bash
ollama pull gpt-oss:20b
```

This is ~12 GB. Requires the hardware noted in Step 0.

Verify:
```bash
ollama list | grep gpt-oss
```

---

## 4. Clone the distribution repo

```bash
git clone https://github.com/Patchoulab/community-brain-distribution
cd community-brain-distribution
./verify-install.sh --step 4
```

---

## 5. Configure your .env

```bash
cp .env.example .env
```

Open `.env` in your editor. Set the required values:

- `WEBUI_SECRET_KEY`: generate with `openssl rand -hex 32`, paste the output here.
- `OLLAMA_BASE_URL`: leave at `http://host.docker.internal:11434` unless you have a custom Ollama setup.

Then **uncomment exactly one inference block**:

- **Option A — Local Ollama chat**: uncomment the `INFERENCE_LOCAL_MODEL=gpt-oss:20b` line.
- **Option B — Cloud chat**: uncomment all three `OPENAI_API_*` and `INFERENCE_CLOUD_MODEL` lines, and fill in your API base URL, key, and model name.

For OpenRouter (which proxies Anthropic, Gemini, OpenAI, etc.):
- `OPENAI_API_BASE_URL=https://openrouter.ai/api/v1`
- `OPENAI_API_KEY=sk-or-v1-...` (get one at https://openrouter.ai/keys)
- `INFERENCE_CLOUD_MODEL=anthropic/claude-sonnet-4.6` (or another model from https://openrouter.ai/models)

Verify:
```bash
./verify-install.sh --step 5
```

---

## 6. Download the corpus

```bash
./download-corpus.sh
```

This downloads about 15 MB and extracts it to `./corpus/` (about 25 MB). On second run with the same version, it short-circuits to a no-op.

If you ever need to roll back, `./corpus.previous/` keeps the immediately-prior version. After you swap the two folders, run `docker compose restart retrieval-server`: a running server keeps the folder it started with.

Verify:
```bash
./verify-install.sh --step 6
```

---

## 7. Start the stack

```bash
docker compose up -d
```

This pulls the pinned `retrieval-server` and `open-webui` images (first run only; ~2 GB to download, ~7 GB on disk) and starts both containers. Open WebUI can take a few minutes to start the first time.

Verify:
```bash
./verify-install.sh --step 7
```

This checks:
- Both containers running
- Both ports bound to `127.0.0.1` (not LAN-exposed)
- `/health` returns 200 with `distribution_mode: true`
- `/health.schema_version` matches `corpus-manifest.json`
- `/health.embedding_model` matches `corpus-manifest.json`
- `/query` answers a question, so the retrieval server can reach Ollama

---

## 8. Configure Open WebUI

Open `http://127.0.0.1:3000` in your browser and click **Get started**. Enter a name, an email address and a password, then click **Create Admin Account**. This account exists only on your computer: nothing is emailed, and the address doesn't have to be real. Write the password down, because there is no "forgot password" link.

The first account is the administrator, and creating it closes sign-up for everyone else.

"Settings" below means: click your initial at the bottom left, then **Settings**.

### 8a. Verify the inference connection (already auto-configured from .env)

Settings → Connections (under "AI").

- **Local mode (Option A):** the list should show the address from `OLLAMA_BASE_URL`, marked "Ollama" and switched on.
- **Cloud mode (Option B):** the list should show the address from `OPENAI_API_BASE_URL`, marked "OpenAI-Compatible" and switched on.

**You do NOT paste credentials in the GUI.** They came in via `.env`. Open WebUI reads these `.env` values only the first time it starts. To change a connection after that, change it on this page.

### 8b. Create the custom "community-brain" model

Workspace (in the left sidebar) → Models → **+**.

- **Name:** `community-brain`
- **Base model:** `gpt-oss:20b` (local mode) or your cloud model (e.g. `anthropic/claude-sonnet-4.6`)
- **System prompt:** open `inference-guidelines.md` (in this directory) and paste the entire file content into the system-prompt field.
- Click **Save & Create**.

### 8c. Add + enable the filter

Settings → Functions (under "Capabilities") → **+**.

- **Function Name:** `Community Brain`. **Function Description:** anything, e.g. `Community Brain`.
- Delete the example code, then paste the entire content of `community_brain_filter.py` (in this directory) in its place.
- Click **Save**, then **Confirm**. The warning is there because a filter is a program that runs inside Open WebUI.
- Back in the list, switch the filter on, then either:
  - open its **More** menu (the three dots) and switch on **Global**, OR
  - attach it to the `community-brain` model from Step 8b: edit the model and add it under **Filters**.

To replace the filter's code later: **More** → **Edit**, paste the new code, **Save**.

### 8d. Configure the filter valves

Open the filter's valve settings (the gear icon next to it in Settings →
Functions).

- `retrieval_url` — defaults to `http://retrieval-server:8999/query`, which is
  correct for this compose stack. Leave it unless you moved the retrieval
  server. Older filters default to `http://host.docker.internal:8999/query`,
  which doesn't work with Docker on Linux. If you installed one, set the address
  above, or replace its code with the current one (end of Step 8c).
- `api_key` — leave empty unless you put an authenticating proxy in front of
  the retrieval server.
- `citation_guard` (new in v1.1.0) — `annotate` (default: appends an automated
  "Grounding check" warning when the model cites session dates or sources that
  are not in the retrieved context), `strip` (also redacts those tokens), or
  `off`.

> **Deleting the filter and adding it again resets ALL valves to their
> defaults.** Set the ones you had changed again. Editing its code keeps them.

---

## 9. End-to-end validation

### 9a. Server-side checks (deterministic)

```bash
curl -s http://127.0.0.1:8999/sessions | jq '.sessions | length'
```
Expected: matches `session_count` in `./corpus/corpus-manifest.json`.

```bash
curl -s http://127.0.0.1:8999/health | jq '{schema_version, embedding_model}'
jq '{schema_version, embedding_model}' ./corpus/corpus-manifest.json
```
Expected: both fields match between server and manifest.

### 9b. Open WebUI retrieval smoke test (qualitative)

In OWUI chat, select the `community-brain` model. Send a content question you know the corpus can answer, e.g.:

> Summarize a recent discussion about pricing in the coaching calls.

Expected: the response contains a `[corpus summary: of the N retrieved chunks, ...]` line above the answer (rendered by the filter), and citations include session IDs that match values from `/sessions`. Click a citation; it should show a quote that resolves to actual corpus content.

If the response doesn't include the `[corpus summary: ...]` line: the filter is not attached. Re-check Step 8c.

---

## Troubleshooting

See [`docs/troubleshooting.md`](./docs/troubleshooting.md).

---

## Upgrading

New releases can bring a new corpus, a new retrieval server or a newer Open WebUI with its vendor's security updates ([release notes](https://github.com/open-webui/open-webui/releases)). Your accounts, chats and settings are kept.

**1. Back up Open WebUI first.** This copies its data (about 1 GB, chats included, so keep it private) to `./open-webui-backup`:

```bash
docker compose stop open-webui && docker compose cp open-webui:/app/backend/data ./open-webui-backup
```

If you have an `open-webui-backup` folder from an earlier upgrade, rename or delete it before you run this.

**2. Upgrade:**

```bash
git pull
./verify-install.sh --check-required-env  # warn about new required keys, or a missing backup
./download-corpus.sh                      # latest release; no-op if already extracted
docker compose pull                       # download the new images
docker compose up -d                      # restart with them
./verify-install.sh --post-install        # confirm green
```

Open WebUI converts its database when it first starts, which can take a few minutes; don't stop it meanwhile. Then reload the page in your browser, and sign in again if it asks.

If the release notes say the filter changed, replace its code too (end of Step 8c). v1.1.0 changed it.

### New in retrieval server 1.2.0

It replaces version 0.5.0. If you only use Open WebUI, there is nothing to change: your corpus, chats, settings and filter keep working, and searches give the same results.

- **Security updates.** The old server was built on 2026-09-01. The new one has the fixes published since then. Some known vulnerabilities in its Debian system packages remain.
- **It only answers to the names it knows:** `localhost`, `127.0.0.1`, `retrieval-server` and `host.docker.internal`. The old one answered to any name, which can let a website you visit read your corpus through your browser. If you call port 8999 by another name, such as your own proxy's or your computer's network address, you now get error 400 until you [add that name](./docs/troubleshooting.md#step-7-stack-startup).

### Going back

**From retrieval server 1.2.0 to 0.5.0.** You don't need the backup, and you keep everything:

```bash
git checkout 9cfdcdc docker-compose.yml   # the last one with 0.5.0
docker compose up -d
```

**From Open WebUI 0.14.3 to 0.6.43.** This needs the backup, because the old version can't read the converted database. It also brings back retrieval server 0.5.0. This deletes everything you did in Open WebUI since the backup, so check that `./open-webui-backup/webui.db` exists first:

```bash
git checkout 07d9b39 docker-compose.yml   # the last one with 0.6.43
docker compose down --volumes             # deletes Open WebUI's data
docker compose create
docker compose cp ./open-webui-backup/. open-webui:/app/backend/data
docker compose up -d
```

**To upgrade again later,** run `git checkout HEAD docker-compose.yml` first, then steps 1 and 2 above.
