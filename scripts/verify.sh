#!/usr/bin/env bash
# Everything CI checks, in one command you can also run yourself.
#
#   scripts/verify.sh checks    lint, tests, image pins (seconds)
#   scripts/verify.sh install   install the committed HEAD as a new user would,
#                               then ask it a question (a minute or two)
#   scripts/verify.sh upgrade   upgrade Open WebUI from its previous version, then
#                               go back, and look for the user's data each time
#                               (a minute or two)
#   scripts/verify.sh           all of them
#
# `install` and `upgrade` work in a temporary clone with their own compose
# project, so your ./corpus, .env and Open WebUI data are never touched. They do
# need ports 3000 and 8999, so stop your own stack first. `gh` must be logged in,
# as for users.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
CLONE="$WORK/community-brain-distribution"
# What users upgrade from. When docker-compose.yml gets a new version, put the
# version it replaces here.
OLD_OPEN_WEBUI=ghcr.io/open-webui/open-webui:v0.6.43@sha256:9cb724e0bc84f05ba2f81a3da5f53f5add07e1001065d83f3b6b70b9a9eeef19
MOCK_PORT=11499
MOCK_PID=""
STACK_UP=""
export COMPOSE_PROJECT_NAME=community-brain-verify

cleanup() {
    status=$?
    if [[ -n "$STACK_UP" ]]; then
        cd "$CLONE"
        if (( status != 0 )); then
            docker compose ps --all || true
            docker compose logs --no-color --tail 100 || true
            cat "$WORK/mock-ollama.log" || true
        fi
        docker compose down --volumes >/dev/null 2>&1 || true
    fi
    if [[ -n "$MOCK_PID" ]]; then
        { kill "$MOCK_PID"; wait "$MOCK_PID"; } 2>/dev/null || true
    fi
    rm -rf "$WORK"
    exit "$status"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$*"; }

# A fresh clone of HEAD with .env filled in as INSTALL.md step 5 says.
clone_as_new_user() {
    [[ -d "$CLONE" ]] && return
    git clone --quiet --depth 1 "file://$ROOT" "$CLONE"
    sed -e "s|^OLLAMA_BASE_URL=.*|OLLAMA_BASE_URL=http://host.docker.internal:${MOCK_PORT}|" \
        -e "s|^WEBUI_SECRET_KEY=$|WEBUI_SECRET_KEY=$(openssl rand -hex 32)|" \
        -e "s|^# INFERENCE_LOCAL_MODEL=|INFERENCE_LOCAL_MODEL=|" \
        "$CLONE/.env.example" > "$CLONE/.env"
    # The Open WebUI image contains its embedding model. By default it still
    # asks Hugging Face for a newer copy at each start; HF_HUB_OFFLINE=1 skips
    # that, so a slow Hugging Face can't fail an unrelated pull request.
    echo "HF_HUB_OFFLINE=${HF_HUB_OFFLINE:-0}" >> "$CLONE/.env"
}

start_mock_ollama() {
    [[ -z "$MOCK_PID" ]] || return 0
    python3 "$ROOT/tests/mock_ollama.py" "$MOCK_PORT" 2>"$WORK/mock-ollama.log" &
    MOCK_PID=$!
}

# Users have no registry login, so neither does anything below.
forget_registry_logins() {
    local host plugins="${DOCKER_CONFIG:-$HOME/.docker}/cli-plugins"
    host="$(docker context inspect --format '{{.Endpoints.docker.Host}}')"
    mkdir -p "$WORK/docker"
    [[ ! -d "$plugins" ]] || ln -sfn "$plugins" "$WORK/docker/cli-plugins"
    export DOCKER_HOST="${DOCKER_HOST:-$host}" DOCKER_CONFIG="$WORK/docker"
}

check_image_pins() {
    local image images platforms platform
    images="$(cd "$CLONE" && docker compose config --images)"
    while IFS= read -r image; do
        if ! [[ "$image" =~ @sha256:[0-9a-f]{64}$ ]]; then
            echo "ERROR: not pinned by digest: $image" >&2
            return 1
        fi
        # CI runs on amd64 only; a pin without arm64 would break Apple Silicon.
        platforms="$(docker manifest inspect "$image" |
            jq -r '.manifests[]?.platform | "\(.os)/\(.architecture)"')"
        for platform in linux/amd64 linux/arm64; do
            if ! grep -qx "$platform" <<< "$platforms"; then
                echo "ERROR: no $platform in $image" >&2
                return 1
            fi
        done
        echo "ok: $image"
    done <<< "$images"
}

# Published on this computer only, with the settings Open WebUI's vendor
# recommends for that.
check_compose_settings() {
    local config
    config="$(cd "$CLONE" && docker compose config --format json)"
    jq -e '[.services[].ports[]] | length == 2 and all(.host_ip == "127.0.0.1")' \
        <<< "$config" >/dev/null || { echo "ERROR: a port is not local only" >&2; return 1; }
    jq -e '.services["open-webui"].environment |
        .CORS_ALLOW_ORIGIN == "http://127.0.0.1:3000;http://localhost:3000" and
        .FORWARDED_ALLOW_IPS == "127.0.0.1"' \
        <<< "$config" >/dev/null || { echo "ERROR: an Open WebUI setting is missing" >&2; return 1; }
    echo "ok: both ports are local only, and Open WebUI has its settings"
}

checks() {
    cd "$ROOT"
    step "ShellCheck and ruff"
    python3 -m venv "$WORK/venv"
    "$WORK/venv/bin/pip" install --quiet --disable-pip-version-check \
        --require-hashes -r scripts/requirements-lint.txt
    "$WORK/venv/bin/shellcheck" --severity=warning ./*.sh scripts/*.sh
    "$WORK/venv/bin/ruff" check --isolated --no-cache --select E4,E7,E9,F .

    step "Tests"
    python3 -m unittest discover -s tests -v

    step "Images are pinned by digest and public, for amd64 and arm64"
    clone_as_new_user
    forget_registry_logins
    check_image_pins

    step "Ports and Open WebUI's settings"
    check_compose_settings
}

wait_for() {
    echo "waiting for $1"
    curl --silent --show-error --fail --output /dev/null --max-time 5 \
        --retry 300 --retry-delay 1 --retry-max-time 300 --retry-all-errors \
        "$1" 2>"$WORK/wait.log" || { tail -1 "$WORK/wait.log" >&2; return 1; }
}

install() {
    local route status
    clone_as_new_user
    cd "$CLONE"

    step "Installing $(git log -1 --format='%h %s')"
    start_mock_ollama
    ./verify-install.sh --step 4
    ./verify-install.sh --step 5
    ./download-corpus.sh

    step "Starting the stack"
    forget_registry_logins
    STACK_UP=1
    docker compose pull --quiet
    docker compose up --detach
    wait_for http://127.0.0.1:8999/health
    wait_for http://127.0.0.1:3000/health
    ./verify-install.sh --post-install

    step "The retrieval server has no write routes"
    for route in ingest reindex; do
        status="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:8999/$route" -d '{}')"
        echo "/$route: HTTP $status"
        [[ "$status" == 404 ]]
    done

    step "A question in Open WebUI reaches the corpus through the filter"
    python3 "$ROOT/tests/ask_open_webui.py" community_brain_filter.py

    step "Open WebUI has no complaint about its allowed origins"
    docker compose logs --no-color open-webui > "$WORK/open-webui.log"
    if grep -A 8 "CORS_ALLOW_ORIGIN IS" "$WORK/open-webui.log"; then
        return 1
    fi
    echo "ok"
    docker compose down --volumes
}

use_old_open_webui() {
    sed -i.new "s|image: ghcr.io/open-webui/.*|image: $OLD_OPEN_WEBUI|" docker-compose.yml
    grep -qxF "$OLD_OPEN_WEBUI" <<< "$(docker compose config --images)"
}

# The commands are the ones in INSTALL.md, "Upgrading", except that this swaps
# the image itself instead of using git: a shallow clone has no older commit.
upgrade() {
    clone_as_new_user
    cd "$CLONE"
    start_mock_ollama
    ./download-corpus.sh

    step "Starting the previous Open WebUI, with a user's data"
    forget_registry_logins
    STACK_UP=1
    docker compose pull --quiet
    use_old_open_webui
    docker compose pull --quiet
    docker compose up --detach
    wait_for http://127.0.0.1:8999/health
    wait_for http://127.0.0.1:3000/health
    curl -sf http://127.0.0.1:3000/api/version && echo
    python3 "$ROOT/tests/ask_open_webui.py" community_brain_filter.py
    python3 "$ROOT/tests/upgrade_open_webui.py" save

    step "Backing up, then upgrading"
    git checkout --quiet docker-compose.yml
    if ./verify-install.sh --check-required-env; then
        echo "ERROR: no reminder to back up before the upgrade" >&2
        return 1
    fi
    docker compose stop open-webui && docker compose cp open-webui:/app/backend/data ./open-webui-backup
    ./verify-install.sh --check-required-env
    docker compose up -d
    ./verify-install.sh --post-install
    python3 "$ROOT/tests/upgrade_open_webui.py" check

    step "Going back to the previous version, with the backup"
    use_old_open_webui
    docker compose down --volumes
    docker compose create
    docker compose cp ./open-webui-backup/. open-webui:/app/backend/data
    docker compose up -d
    ./verify-install.sh --post-install
    curl -sf http://127.0.0.1:3000/api/version && echo
    python3 "$ROOT/tests/upgrade_open_webui.py" check
    docker compose down --volumes
}

case "${1:-all}" in
    checks)  checks ;;
    install) install ;;
    upgrade) upgrade ;;
    all)     checks; install; upgrade ;;
    *)       echo "usage: $0 [checks|install|upgrade]" >&2; exit 2 ;;
esac
