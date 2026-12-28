#!/usr/bin/env bash
# Everything CI checks, in one command you can also run yourself.
#
#   scripts/verify.sh checks    lint, tests, image pins (seconds)
#   scripts/verify.sh install   install the committed HEAD as a new user would,
#                               then ask it a question (a minute or two)
#   scripts/verify.sh upgrade   install the previous version, upgrade it to the
#                               committed HEAD, then go back, and look for the
#                               user's data each time (a minute or two)
#   scripts/verify.sh upgrade-open-webui
#                               the same from Open WebUI 0.6.43, whose database
#                               needs the backup to go back (two minutes)
#   scripts/verify.sh           all of them
#
# All but `checks` work in a temporary clone with their own compose
# project, so your ./corpus, .env and Open WebUI data are never touched. They do
# need ports 3000 and 8999, so stop your own stack first. `gh` must be logged in,
# as for users.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
CLONE="$WORK/community-brain-distribution"
# What users upgrade from: the commits that INSTALL.md, "Going back", names. When
# docker-compose.yml gets a new version, put the last commit without it here.
PREVIOUS=9cfdcdc       # retrieval server 0.5.0, Open WebUI 0.14.3
OLD_OPEN_WEBUI=07d9b39 # retrieval server 0.5.0, Open WebUI 0.6.43
# Names that work without RETRIEVAL_ALLOWED_HOSTS, as .env.example says.
DEFAULT_HOSTS=(localhost:8999 127.0.0.1:8999 retrieval-server:8999 host.docker.internal:8999)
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

# .env as INSTALL.md step 5 says.
fill_in_env() {
    sed -e "s|^OLLAMA_BASE_URL=.*|OLLAMA_BASE_URL=http://host.docker.internal:${MOCK_PORT}|" \
        -e "s|^WEBUI_SECRET_KEY=$|WEBUI_SECRET_KEY=$(openssl rand -hex 32)|" \
        -e "s|^# INFERENCE_LOCAL_MODEL=|INFERENCE_LOCAL_MODEL=|" \
        "$CLONE/.env.example" > "$CLONE/.env"
    # The Open WebUI image contains its embedding model. By default it still
    # asks Hugging Face for a newer copy at each start; HF_HUB_OFFLINE=1 skips
    # that, so a slow Hugging Face can't fail an unrelated pull request.
    echo "HF_HUB_OFFLINE=${HF_HUB_OFFLINE:-0}" >> "$CLONE/.env"
}

# A fresh clone of HEAD.
clone_as_new_user() {
    CLONE="$WORK/community-brain-distribution"
    [[ -d "$CLONE" ]] && return
    git clone --quiet --depth 1 "file://$ROOT" "$CLONE"
    fill_in_env
}

# A clone from when commit $1 was the newest: `git pull` there brings HEAD.
clone_as_user_of() {
    CLONE="$WORK/installed-at-$1"
    if [[ ! -d "$WORK/origin.git" ]]; then
        git init --quiet --bare --initial-branch main "$WORK/origin.git"
        git -C "$ROOT" push --quiet --no-verify "$WORK/origin.git" HEAD:refs/heads/main
    fi
    git clone --quiet "$WORK/origin.git" "$CLONE"
    git -C "$CLONE" reset --quiet --hard "$1"
    fill_in_env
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

# expect_status STATUS NAME...: the retrieval server's answer to these host names.
expect_status() {
    local expected="$1" name status
    shift
    for name in "$@"; do
        status="$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $name" http://127.0.0.1:8999/health)"
        echo "$name: HTTP $status"
        [[ "$status" == "$expected" ]]
    done
}

versions() {
    echo "retrieval server $(curl -sf http://127.0.0.1:8999/health | jq -r .server_version)," \
        "Open WebUI $(curl -sf http://127.0.0.1:3000/api/version | jq -r .version)"
}

# Ask the server for its sessions and chunks, and compare with ./corpus.
expect_corpus_on_disk() {
    local served disk
    wait_for http://127.0.0.1:8999/health
    served="$(curl -sf http://127.0.0.1:8999/sessions |
        jq -c '[(.sessions | length), ([.sessions[].chunk_counts[]] | add)]')"
    disk="$(jq -c '[.session_count, .chunk_count]' corpus/corpus-manifest.json)"
    echo "[sessions, chunks]: the server has $served, ./corpus has $disk"
    [[ "$served" == "$disk" ]]
}

open_webui_start() {
    docker inspect --format '{{.State.StartedAt}}' "$(docker compose ps --quiet open-webui)"
}

install() {
    local route status started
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

    step "The retrieval server refuses other host names, until .env has them"
    expect_status 200 "${DEFAULT_HOSTS[@]}"
    expect_status 400 brain.example.com other.example.com
    sed -i.bak "s|^# RETRIEVAL_ALLOWED_HOSTS=|RETRIEVAL_ALLOWED_HOSTS=|" .env
    docker compose up -d
    wait_for http://127.0.0.1:8999/health
    expect_status 200 "${DEFAULT_HOSTS[@]}" brain.example.com
    expect_status 400 other.example.com

    step "A newer corpus reaches the running server, and Open WebUI keeps running"
    CORPUS_VERSION=v1.2.0 ./download-corpus.sh
    docker compose up -d --force-recreate retrieval-server
    expect_corpus_on_disk
    started="$(open_webui_start)"
    ./download-corpus.sh
    docker compose pull --quiet
    docker compose up -d
    expect_corpus_on_disk
    ./verify-install.sh --post-install
    [[ "$(open_webui_start)" == "$started" ]]

    step "verify-install.sh notices a server on another corpus"
    mv corpus corpus.new
    mv corpus.previous corpus
    if ./verify-install.sh --post-install > "$WORK/stale.log"; then
        echo "ERROR: it did not" >&2
        return 1
    fi
    grep -A 1 "does not use the corpus" "$WORK/stale.log"
    docker compose down --volumes
}

back_up() {
    docker compose stop open-webui && docker compose cp open-webui:/app/backend/data ./open-webui-backup
}

# The user's data is there, and a question gets an answer from the corpus.
check_user_data() {
    local corpus=corpus
    python3 "$ROOT/tests/upgrade_open_webui.py" check
    # download-corpus.sh keeps the old corpus next to a newer one.
    [[ ! -d corpus.previous ]] || corpus=corpus.previous
    diff -rq "$WORK/corpus-before" "$corpus"
    cmp "$WORK/env-before" .env
    echo "ok: .env and the user's corpus (now in ./$corpus) are unchanged"
}

# upgrade COMMIT CORPUS: from an install of that commit, with that corpus. The
# commands are the ones in INSTALL.md, "Upgrading".
upgrade() {
    local from="$1" before after
    clone_as_user_of "$from"
    cd "$CLONE"
    start_mock_ollama

    step "Installing $(git log -1 --format='%h of %cs'), with a user's data"
    CORPUS_VERSION="$2" ./download-corpus.sh
    forget_registry_logins
    STACK_UP=1
    docker compose pull --quiet
    docker compose up --detach
    wait_for http://127.0.0.1:8999/health
    wait_for http://127.0.0.1:3000/health
    python3 "$ROOT/tests/ask_open_webui.py" community_brain_filter.py
    python3 "$ROOT/tests/upgrade_open_webui.py" save
    rm -rf "$WORK/corpus-before"
    cp -R corpus "$WORK/corpus-before"
    cp .env "$WORK/env-before"
    before="$(versions)"
    echo "$before"

    step "Backing up, then upgrading"
    if [[ "$from" == "$OLD_OPEN_WEBUI" ]]; then
        # As a user who forgets the backup.
        git pull --quiet
        if ./verify-install.sh --check-required-env; then
            echo "ERROR: no reminder to back up before the upgrade" >&2
            return 1
        fi
        back_up
    else
        back_up
        git pull --quiet
    fi
    [[ "$(git rev-parse HEAD)" == "$(git -C "$ROOT" rev-parse HEAD)" ]]
    ./verify-install.sh --check-required-env
    ./download-corpus.sh
    docker compose pull --quiet
    docker compose up -d
    ./verify-install.sh --post-install
    after="$(versions)"
    echo "$before -> $after"
    [[ "$after" != "$before" ]]
    check_user_data
    expect_status 200 "${DEFAULT_HOSTS[@]}"
    expect_status 400 brain.example.com

    step "Going back to the previous version"
    git checkout "$from" docker-compose.yml
    if [[ "$from" == "$OLD_OPEN_WEBUI" ]]; then
        docker compose down --volumes
        docker compose create
        docker compose cp ./open-webui-backup/. open-webui:/app/backend/data
    fi
    docker compose up -d
    ./verify-install.sh --post-install
    after="$(versions)"
    echo "$after"
    [[ "$after" == "$before" ]]
    check_user_data
    docker compose down --volumes
}

case "${1:-all}" in
    checks)  checks ;;
    install) install ;;
    # The newest corpus stays as it is; the older one is replaced on the way.
    upgrade) upgrade "$PREVIOUS" latest ;;
    upgrade-open-webui) upgrade "$OLD_OPEN_WEBUI" v1.1.0 ;;
    all)     checks; install; upgrade "$PREVIOUS" latest; upgrade "$OLD_OPEN_WEBUI" v1.1.0 ;;
    *)       echo "usage: $0 [checks|install|upgrade|upgrade-open-webui]" >&2; exit 2 ;;
esac
