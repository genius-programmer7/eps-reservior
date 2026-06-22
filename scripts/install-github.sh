#!/usr/bin/env bash
set -euo pipefail

EPS_HOME="${EPS_HOME:-/opt/eps-reservoir}"
GITHUB_REPO="${GITHUB_REPO:-genius-programmer7/eps-reservior}"
GITHUB_API="${GITHUB_API:-https://api.github.com}"
ENV_TAG="${ENV_TAG:-}"
APP_TAG="${APP_TAG:-}"
DATA_TAG="${DATA_TAG:-}"
MODE="${MODE:-replace}"

log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

die() {
    printf '[ERROR] %s\n' "$*" >&2
    exit 1
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "missing command: $1"
}

github_header_args() {
    GITHUB_CURL_HEADERS=(-H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        GITHUB_CURL_HEADERS=(-H "Authorization: Bearer ${GITHUB_TOKEN}" "${GITHUB_CURL_HEADERS[@]}")
    fi
}

github_get() {
    github_header_args
    curl -fsSL "${GITHUB_CURL_HEADERS[@]}" "$@"
}

ensure_eps_home() {
    local parent
    parent="$(dirname "${EPS_HOME}")"
    if [ ! -d "${EPS_HOME}" ]; then
        if [ -w "${parent}" ]; then
            mkdir -p "${EPS_HOME}"
        else
            sudo mkdir -p "${EPS_HOME}"
            sudo chown -R "$(id -u)":"$(id -g)" "${EPS_HOME}"
        fi
    fi
    if [ ! -w "${EPS_HOME}" ]; then
        sudo chown -R "$(id -u)":"$(id -g)" "${EPS_HOME}"
    fi
    mkdir -p "${EPS_HOME}/bin" "${EPS_HOME}/cache/downloads" "${EPS_HOME}/config"
}

latest_release_tag() {
    local prefix="$1"
    local out="${TMPDIR:-/tmp}/eps-github-releases.$$.json"
    github_get -o "${out}" "${GITHUB_API}/repos/${GITHUB_REPO}/releases?per_page=100"
    python3 - "$out" "$prefix" <<'PY'
import json
import sys
path, prefix = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    releases = json.load(f)
for item in releases:
    tag = item.get("tag_name") or ""
    if tag.startswith(prefix):
        print(tag)
        sys.exit(0)
print("")
PY
}

download_latest_asset_by_prefix() {
    local prefix="$1"
    local pattern="$2"
    local dest_dir="$3"
    local explicit_tag="${4:-}"
    local tag release_file asset_id asset_name
    tag="${explicit_tag:-$(latest_release_tag "${prefix}")}"
    [ -n "${tag}" ] || die "no release found by prefix: ${prefix}"
    release_file="${TMPDIR:-/tmp}/eps-github-release-${tag}.$$.json"
    github_get -o "${release_file}" "${GITHUB_API}/repos/${GITHUB_REPO}/releases/tags/${tag}"
    IFS=$'\t' read -r asset_id asset_name < <(python3 - "$release_file" "$pattern" <<'PY'
import fnmatch
import json
import sys
path, pattern = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    doc = json.load(f)
for item in doc.get("assets", []):
    name = item.get("name") or ""
    if fnmatch.fnmatch(name, pattern):
        print(str(item.get("id") or "") + "\t" + name)
        sys.exit(0)
print("\t")
PY
)
    [ -n "${asset_id}" ] || die "asset not found in ${tag}: ${pattern}"
    mkdir -p "${dest_dir}"
    log "download ${tag}/${asset_name}"
    github_header_args
    curl -fsSL "${GITHUB_CURL_HEADERS[@]}" \
        -H "Accept: application/octet-stream" \
        -o "${dest_dir}/${asset_name}.tmp" \
        "${GITHUB_API}/repos/${GITHUB_REPO}/releases/assets/${asset_id}"
    mv "${dest_dir}/${asset_name}.tmp" "${dest_dir}/${asset_name}"
    echo "${dest_dir}/${asset_name}"
}

need_cmd curl
need_cmd python3
need_cmd tar
ensure_eps_home

if [ -n "${GITHUB_TOKEN:-}" ] && [ ! -f "${EPS_HOME}/config/github.env" ]; then
    cat > "${EPS_HOME}/config/github.env" <<EOF
GITHUB_REPO=${GITHUB_REPO}
GITHUB_TOKEN=${GITHUB_TOKEN}
EOF
    chmod 600 "${EPS_HOME}/config/github.env"
fi

ENV_ASSET="$(download_latest_asset_by_prefix "env-v" "eps-env-*.tar.gz" "${EPS_HOME}/cache/downloads" "${ENV_TAG}")"
log "extract env package to $(dirname "${EPS_HOME}")"
tar -xzf "${ENV_ASSET}" -C "$(dirname "${EPS_HOME}")"

if [ -n "${GITHUB_TOKEN:-}" ] && [ ! -f "${EPS_HOME}/config/github.env" ]; then
    cat > "${EPS_HOME}/config/github.env" <<EOF
GITHUB_REPO=${GITHUB_REPO}
GITHUB_TOKEN=${GITHUB_TOKEN}
EOF
    chmod 600 "${EPS_HOME}/config/github.env"
fi

if [ -x "${EPS_HOME}/bin/update-github.sh" ]; then
    APP_TAG="${APP_TAG}" DATA_TAG="${DATA_TAG}" MODE="${MODE}" "${EPS_HOME}/bin/update-github.sh" --only app
    if [ -x "${EPS_HOME}/bin/bootstrap-env.sh" ]; then
        "${EPS_HOME}/bin/bootstrap-env.sh" install-offline
    fi
    APP_TAG="${APP_TAG}" DATA_TAG="${DATA_TAG}" MODE="${MODE}" "${EPS_HOME}/bin/update-github.sh" --profile data
    "${EPS_HOME}/bin/stop-all.sh" || true
    "${EPS_HOME}/bin/start-all.sh"
else
    die "update-github.sh not found after env install"
fi

log "done: http://127.0.0.1:18080/web/eps/reservoir/dashboard"
