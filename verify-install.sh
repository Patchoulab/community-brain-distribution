#!/usr/bin/env bash
# verify-install.sh — verification harness for Tier B install.
#
# Run after each major install step, or end-to-end after Step 9.
# Idempotent. Per spec §7.
#
# Usage:
#   ./verify-install.sh                          # all checks
#   ./verify-install.sh --step N                 # checks for step N (1-9)
#   ./verify-install.sh --post-install           # end-to-end smoke
#   ./verify-install.sh --check-required-env     # warn if required .env keys
#                                                # (active in .env.example) are
#                                                # missing from local .env.
#                                                # Does NOT compare commented-out
#                                                # optional keys; those are
#                                                # opt-in by design. Also
#                                                # reminds you to back up before
#                                                # Open WebUI changes version.

set -uo pipefail   # NOT -e: we want to keep running after a single check fails

PASS_COUNT=0
FAIL_COUNT=0
declare -a FAILURES=()

# Color codes; degrade gracefully if not a TTY.
if [[ -t 1 ]]; then
    GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[0;33m'; NC='\033[0m'
else
    GREEN=''; RED=''; YELLOW=''; NC=''
fi

ok()  { PASS_COUNT=$((PASS_COUNT+1)); printf "${GREEN}[✓]${NC} %s\n" "$1"; }
bad() {
    FAIL_COUNT=$((FAIL_COUNT+1))
    FAILURES+=("$1")
    printf "${RED}[✗]${NC} %s\n" "$1"
    [[ -n "${2:-}" ]] && printf "    ${YELLOW}→${NC} %s\n" "$2"
}

# Detect SHA256 tool (macOS uses shasum -a 256; Linux uses sha256sum).
sha256_cmd() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        return 2
    fi
}

# === Individual checks ===

check_docker() {
    if command -v docker >/dev/null 2>&1; then
        ok "docker installed ($(docker --version 2>&1 | head -1))"
    else
        bad "docker not installed" "install Docker Desktop or docker-ce"
    fi

    if docker compose version >/dev/null 2>&1; then
        ok "docker compose v2 ($(docker compose version --short 2>&1))"
    else
        bad "docker compose v2 missing" \
            "v1 'docker-compose' is unsupported; upgrade to v2 plugin"
    fi
}

check_ollama() {
    local url="${OLLAMA_BASE_URL:-http://host.docker.internal:11434}"
    # Convert host.docker.internal to localhost for direct testing from
    # the recipient's shell (not from inside a container).
    local probe_url="${url/host.docker.internal/localhost}"
    if curl -sf "${probe_url}/api/tags" >/dev/null 2>&1; then
        ok "Ollama reachable at ${probe_url}"
        if grep -q '"name":\s*"nomic-embed-text' <<< "$(curl -s "${probe_url}/api/tags")"; then
            ok "nomic-embed-text model is pulled"
        else
            bad "nomic-embed-text model not in Ollama" \
                "run: ollama pull nomic-embed-text"
        fi
    else
        bad "Ollama not reachable at ${probe_url}" \
            "start Ollama (mac/win: open Ollama app; linux: ollama serve)"
    fi
}

check_env_file() {
    if [[ ! -f .env ]]; then
        bad ".env does not exist" "run: cp .env.example .env  and fill in the required values"
        return
    fi
    ok ".env exists"

    # WEBUI_SECRET_KEY must be set and non-empty.
    if grep -qE '^WEBUI_SECRET_KEY=.+' .env; then
        ok "WEBUI_SECRET_KEY is set"
    else
        bad "WEBUI_SECRET_KEY is empty" \
            "generate one: openssl rand -hex 32 and paste into .env"
    fi

    # Exactly one inference block uncommented.
    local local_set=0 cloud_set=0
    grep -qE '^INFERENCE_LOCAL_MODEL=' .env && local_set=1
    grep -qE '^OPENAI_API_BASE_URL=' .env && cloud_set=1
    if (( local_set + cloud_set == 0 )); then
        bad "no inference mode configured" \
            "uncomment EXACTLY ONE block in .env (Option A or Option B)"
    elif (( local_set + cloud_set == 2 )); then
        bad "both inference modes configured" \
            "uncomment EXACTLY ONE block in .env, not both"
    else
        ok "exactly one inference mode configured"
    fi
}

check_corpus() {
    if [[ ! -d ./corpus ]]; then
        bad "./corpus directory missing" "run: ./download-corpus.sh"
        return
    fi
    if [[ ! -d ./corpus/lancedb/nomic-v1/chunks.lance ]]; then
        bad "./corpus/lancedb/nomic-v1/chunks.lance missing" \
            "run: ./download-corpus.sh (your corpus is incomplete)"
        return
    fi
    ok "corpus directory present"

    if [[ ! -f ./corpus/corpus-manifest.json ]]; then
        bad "./corpus/corpus-manifest.json missing" \
            "run: ./download-corpus.sh"
        return
    fi
    ok "corpus-manifest.json present"
}

check_local_port() {
    local service="$1" port="$2" expected="$3" binding
    binding=$(docker compose port "$service" "$port" 2>/dev/null || echo "")
    if [[ "$binding" == 127.0.0.1:* ]]; then
        ok "${service} bound to 127.0.0.1"
    else
        bad "${service} binding looks wrong: ${binding}" \
            "docker-compose.yml ports: should be \"${expected}\""
    fi
}

check_stack_running() {
    local running
    running=$(docker compose ps --status running 2>/dev/null)
    if ! grep -q retrieval-server <<< "$running"; then
        bad "retrieval-server container is not running" \
            "run: docker compose up -d"
        return
    fi
    ok "retrieval-server container running"

    if ! grep -q open-webui <<< "$running"; then
        bad "open-webui container is not running" \
            "run: docker compose up -d"
        return
    fi
    ok "open-webui container running"

    # Check 127.0.0.1 binding (not 0.0.0.0).
    check_local_port retrieval-server 8999 "127.0.0.1:8999:8999"
    check_local_port open-webui 8080 "127.0.0.1:3000:8080"
}

# Does a service answer? If its container runs, give it time to start.
answers() {
    local service="$1" url="$2" seconds="$3" end
    curl -sf -m 5 "$url" -o /dev/null && return
    grep -q "$service" <<< "$(docker compose ps --status running 2>/dev/null)" || return
    echo "    waiting up to ${seconds} seconds for ${service} to start"
    end=$((SECONDS + seconds))
    while (( SECONDS < end )); do
        sleep 1
        curl -sf -m 5 "$url" -o /dev/null && return
    done
    return 1
}

check_health_and_manifest_match() {
    local health_json
    answers retrieval-server http://127.0.0.1:8999/health 30
    health_json=$(curl -sf http://127.0.0.1:8999/health 2>/dev/null || echo "")
    if [[ -z "$health_json" ]]; then
        bad "/health unreachable on 127.0.0.1:8999" \
            "check: docker compose logs retrieval-server"
        return
    fi
    ok "/health returns 200"

    if ! command -v jq >/dev/null 2>&1; then
        bad "jq not installed" "install jq (brew install jq or apt install jq)"
        return
    fi

    local server_schema server_embed server_dm
    server_schema=$(echo "$health_json" | jq -r '.schema_version')
    server_embed=$(echo "$health_json" | jq -r '.embedding_model')
    server_dm=$(echo "$health_json" | jq -r '.distribution_mode')

    if [[ "$server_dm" != "true" ]]; then
        bad "/health.distribution_mode is not true: ${server_dm}" \
            "image was built without COMMUNITY_BRAIN_DISTRIBUTION_MODE=true in compose"
    else
        ok "/health.distribution_mode is true"
    fi

    if [[ ! -f ./corpus/corpus-manifest.json ]]; then
        return  # already reported by check_corpus
    fi
    local manifest_schema manifest_embed
    manifest_schema=$(jq -r '.schema_version' ./corpus/corpus-manifest.json)
    manifest_embed=$(jq -r '.embedding_model' ./corpus/corpus-manifest.json)

    if [[ "$server_schema" == "$manifest_schema" ]]; then
        ok "schema_version matches (${server_schema})"
    else
        bad "schema_version mismatch: server=${server_schema} corpus=${manifest_schema}" \
            "re-fetch corpus: ./download-corpus.sh"
    fi
    if [[ "$server_embed" == "$manifest_embed" ]]; then
        ok "embedding_model matches (${server_embed})"
    else
        bad "embedding_model mismatch: server=${server_embed} corpus=${manifest_embed}" \
            "your server and corpus were embedded by different models"
    fi
}

# /data in the container is the ./corpus it started with. After an update that
# can be a folder that was moved away or deleted since.
check_server_uses_corpus() {
    local served
    [[ -f ./corpus/corpus-manifest.json ]] || return  # already reported by check_corpus
    grep -q retrieval-server <<< "$(docker compose ps --status running 2>/dev/null)" || return
    served=$(docker compose exec -T retrieval-server cat /data/corpus-manifest.json 2>/dev/null)
    if [[ "$served" == "$(cat ./corpus/corpus-manifest.json)" ]]; then
        ok "retrieval-server uses the corpus in ./corpus"
    else
        bad "retrieval-server does not use the corpus in ./corpus, but an older or deleted one" \
            "run: docker compose restart retrieval-server"
    fi
}

check_sessions_count_matches_manifest() {
    if [[ ! -f ./corpus/corpus-manifest.json ]]; then return; fi
    if ! command -v jq >/dev/null 2>&1; then return; fi
    local expected actual
    expected=$(jq -r '.session_count' ./corpus/corpus-manifest.json)
    actual=$(curl -sf http://127.0.0.1:8999/sessions 2>/dev/null \
             | jq -r '.sessions | length' 2>/dev/null || echo "")
    if [[ -z "$actual" ]]; then
        bad "/sessions unreachable or malformed" \
            "check: docker compose logs retrieval-server"
        return
    fi
    if [[ "$expected" == "$actual" ]]; then
        ok "/sessions count matches manifest (${expected})"
    else
        bad "/sessions count mismatch: server=${actual} manifest=${expected}" \
            "run: docker compose restart retrieval-server"
    fi
}

check_query_answers() {
    # The only check that needs the container to reach Ollama; the Ollama check
    # above runs on the host, where a loopback-only Ollama also answers.
    if curl -sf -o /dev/null -X POST http://127.0.0.1:8999/query \
        -H 'Content-Type: application/json' -d '{"question": "test", "top_k": 1}'; then
        ok "/query answers a question"
    else
        bad "/query failed" \
            "Linux: the containers can't reach Ollama until it listens on all interfaces (INSTALL.md step 1); else: docker compose logs retrieval-server"
    fi
}

check_owui_reachable() {
    # A first start, or the first one after an upgrade, can take a few minutes.
    if answers open-webui http://127.0.0.1:3000/health 180; then
        ok "Open WebUI reachable on 127.0.0.1:3000"
        check_owui_version
    else
        bad "Open WebUI not reachable on 127.0.0.1:3000" \
            "check: docker compose logs open-webui"
    fi
}

# Empty if docker-compose.yml has another image, by the user's choice.
owui_expected_version() {
    sed -nE 's|^ *image: ghcr\.io/open-webui/open-webui:v([0-9.]+)@.*|\1|p' docker-compose.yml
}

owui_running_version() {
    curl -sf -m 5 http://127.0.0.1:3000/api/version | jq -r '.version'
}

# Runs after `git pull` and before the new version starts. The backup command
# stops Open WebUI, so this passes once the backup is made.
check_owui_backup() {
    local expected actual
    expected=$(owui_expected_version)
    actual=$(owui_running_version)
    if [[ -n "$expected" && -n "$actual" && "$actual" != "$expected" ]]; then
        bad "Open WebUI will change from version ${actual} to ${expected}: back up its data first" \
            "docker compose stop open-webui && docker compose cp open-webui:/app/backend/data ./open-webui-backup"
    fi
}

check_owui_version() {
    local expected actual
    expected=$(owui_expected_version)
    [[ -n "$expected" ]] || return 0
    actual=$(owui_running_version)
    if [[ "$actual" == "$expected" ]]; then
        ok "Open WebUI is version ${expected}"
    else
        bad "Open WebUI is version ${actual:-unknown}, docker-compose.yml has ${expected}" \
            "run: docker compose pull && docker compose up -d"
    fi
}

# === Step dispatchers ===

run_step_1() { check_docker; }
run_step_2() { check_ollama; }
run_step_4() { [[ -d .git ]] && ok "in a git checkout" || bad "not a git checkout" "git clone the distribution repo, then cd in"; }
run_step_5() { check_env_file; }
run_step_6() { check_corpus; }
run_step_7() { check_stack_running; check_health_and_manifest_match; check_server_uses_corpus; check_query_answers; }

run_post_install() {
    check_docker
    check_ollama
    check_env_file
    check_corpus
    check_stack_running
    check_health_and_manifest_match
    check_server_uses_corpus
    check_sessions_count_matches_manifest
    check_query_answers
    check_owui_reachable
}

run_all() { run_post_install; }

# === Main ===

MODE="all"
STEP=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --step) MODE="step"; STEP="$2"; shift 2 ;;
        --post-install) MODE="post"; shift ;;
        --check-required-env) MODE="required-env-drift"; shift ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

# Load .env if present so OLLAMA_BASE_URL etc. are visible to checks.
if [[ -f .env ]]; then
    # shellcheck disable=SC1091
    set -a; source .env; set +a
fi

case "$MODE" in
    all)        run_all ;;
    post)       run_post_install ;;
    step)
        case "$STEP" in
            1) run_step_1 ;;
            2) run_step_2 ;;
            4) run_step_4 ;;
            5) run_step_5 ;;
            6) run_step_6 ;;
            7) run_step_7 ;;
            *) echo "Unknown step: $STEP (valid: 1, 2, 4, 5, 6, 7)" >&2; exit 2 ;;
        esac ;;
    required-env-drift)
        # Compare only ACTIVE (uncommented) keys in .env.example to keys in
        # the recipient's .env. Commented optional keys are intentionally
        # opt-in and not flagged as missing.
        if [[ ! -f .env ]]; then
            bad ".env missing" "cp .env.example .env"
        else
            required_keys=$(grep -oE '^[A-Z_]+=' .env.example | sort -u)
            actual_keys=$(grep -oE '^[A-Z_]+=' .env | sort -u)
            missing=$(comm -23 <(echo "$required_keys") <(echo "$actual_keys"))
            if [[ -n "$missing" ]]; then
                bad "missing required keys in .env vs .env.example:" "$(echo "$missing" | tr '\n' ' ')"
            else
                ok ".env has all required keys from .env.example"
            fi
        fi
        check_owui_backup ;;
esac

echo
if (( FAIL_COUNT == 0 )); then
    printf "${GREEN}All checks passed${NC} (%d)\n" "$PASS_COUNT"
    exit 0
else
    printf "${RED}%d failed${NC} (%d passed)\n" "$FAIL_COUNT" "$PASS_COUNT"
    exit 1
fi
