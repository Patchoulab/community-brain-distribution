#!/usr/bin/env bash
# Everything CI checks, in one command you can also run yourself.
#
#   scripts/verify.sh checks    lint, tests, image pins (seconds)
#   scripts/verify.sh install   install the committed HEAD as a new user would,
#                               then ask it a question (a minute or two)
#   scripts/verify.sh           both
#
# `install` works in a temporary clone with its own compose project, so your
# ./corpus, .env and Open WebUI data are never touched. It does need ports 3000
# and 8999, so stop your own stack first. `gh` must be logged in, as for users.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
CLONE="$WORK/community-brain-distribution"
MOCK_PORT=11499
MOCK_PID=""
STACK_UP=""
UPGRADE_CONTAINER=""
UPGRADE_VOLUME=""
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
    if [[ -n "$UPGRADE_CONTAINER" ]]; then
        docker rm -f "$UPGRADE_CONTAINER" >/dev/null 2>&1 || true
    fi
    if [[ -n "$UPGRADE_VOLUME" ]]; then
        docker volume rm "$UPGRADE_VOLUME" >/dev/null 2>&1 || true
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
        -e "s|^WEBUI_ADMIN_EMAIL=$|WEBUI_ADMIN_EMAIL=owner@example.invalid|" \
        -e "s|^WEBUI_ADMIN_PASSWORD=$|WEBUI_ADMIN_PASSWORD=$(openssl rand -hex 32)|" \
        -e "s|^# INFERENCE_LOCAL_MODEL=|INFERENCE_LOCAL_MODEL=|" \
        "$CLONE/.env.example" > "$CLONE/.env"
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

    clone_as_new_user
    python3 "$ROOT/tests/check_compose.py" "$CLONE"

    step "Images are pinned by digest and public, for amd64 and arm64"
    clone_as_new_user
    forget_registry_logins
    check_image_pins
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
    # The Open WebUI image contains its embedding model. By default it still
    # asks Hugging Face for a newer copy at each start; HF_HUB_OFFLINE=1 skips
    # that, so a slow Hugging Face can't fail an unrelated pull request.
    echo "HF_HUB_OFFLINE=${HF_HUB_OFFLINE:-0}" >> .env

    step "Installing $(git log -1 --format='%h %s')"
    python3 "$ROOT/tests/mock_ollama.py" "$MOCK_PORT" 2>"$WORK/mock-ollama.log" &
    MOCK_PID=$!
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
}

upgrade() {
    local old_image new_image
    clone_as_new_user
    old_image=ghcr.io/open-webui/open-webui@sha256:9cb724e0bc84f05ba2f81a3da5f53f5add07e1001065d83f3b6b70b9a9eeef19
    new_image="$(cd "$CLONE" && docker compose config --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["services"]["open-webui"]["image"])')"
    UPGRADE_CONTAINER="community-brain-upgrade-$$"
    UPGRADE_VOLUME="community-brain-upgrade-$$"
    UPGRADE_TEST_PASSWORD="$(openssl rand -hex 24)"
    export UPGRADE_TEST_PASSWORD
    docker volume create "$UPGRADE_VOLUME" >/dev/null
    docker run -d --name "$UPGRADE_CONTAINER" -p 127.0.0.1:13043:8080 \
        -v "$UPGRADE_VOLUME:/app/backend/data" \
        -e WEBUI_SECRET_KEY=synthetic-upgrade-secret-key-value-12345 \
        -e HF_HUB_OFFLINE=1 "$old_image" >/dev/null
    wait_for http://127.0.0.1:13043/health
    python3 "$ROOT/tests/upgrade_open_webui.py" seed "$WORK/chat-id"
    docker rm -f "$UPGRADE_CONTAINER" >/dev/null
    docker run -d --name "$UPGRADE_CONTAINER" -p 127.0.0.1:13043:8080 \
        -v "$UPGRADE_VOLUME:/app/backend/data" \
        -e WEBUI_SECRET_KEY=synthetic-upgrade-secret-key-value-12345 \
        -e HF_HUB_OFFLINE=1 \
        -e CORS_ALLOW_ORIGIN=http://127.0.0.1:13043 \
        -e WEBUI_URL=http://127.0.0.1:13043 \
        -e WEBUI_ADMIN_EMAIL=unused@example.invalid \
        -e WEBUI_ADMIN_PASSWORD="$UPGRADE_TEST_PASSWORD" \
        "$new_image" >/dev/null
    wait_for http://127.0.0.1:13043/health
    python3 "$ROOT/tests/upgrade_open_webui.py" verify "$WORK/chat-id"
}

case "${1:-all}" in
    checks)  checks ;;
    install) install ;;
    upgrade) upgrade ;;
    all)     checks; install; upgrade ;;
    *)       echo "usage: $0 [checks|install|upgrade]" >&2; exit 2 ;;
esac
