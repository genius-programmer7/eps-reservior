#!/usr/bin/env bash
set -euo pipefail

EPS_HOME="${EPS_HOME:-/opt/eps-reservoir}"
GITHUB_REPO="${GITHUB_REPO:-genius-programmer7/eps-reservior}"
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_BRANCH="${GITHUB_BRANCH:-main}"
RELEASE_TAG="${RELEASE_TAG:-eps-current}"
GITHUB_ENV_FILE="${GITHUB_ENV_FILE:-${EPS_HOME}/config/github.env}"

if [ -f "${GITHUB_ENV_FILE}" ]; then
    set -a
    # shellcheck disable=SC1090
    . "${GITHUB_ENV_FILE}"
    set +a
fi
GITHUB_REPO="${GITHUB_REPO:-genius-programmer7/eps-reservior}"
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_BRANCH="${GITHUB_BRANCH:-main}"
RELEASE_TAG="${RELEASE_TAG:-eps-current}"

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
    local accept="${1:-application/vnd.github+json}"
    GITHUB_CURL_HEADERS=(-H "Accept: ${accept}" -H "X-GitHub-Api-Version: 2022-11-28")
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        GITHUB_CURL_HEADERS=(-H "Authorization: Bearer ${GITHUB_TOKEN}" "${GITHUB_CURL_HEADERS[@]}")
    fi
}

github_get() {
    github_header_args
    curl --http1.1 -fsSL "${GITHUB_CURL_HEADERS[@]}" "$@"
}

download_url_resumable() {
    local url="$1" dest="$2"
    local attempt=1 max_attempts="${GITHUB_DOWNLOAD_ATTEMPTS:-20}"
    local attempt_timeout="${GITHUB_DOWNLOAD_ATTEMPT_TIMEOUT:-900}"
    while [ "${attempt}" -le "${max_attempts}" ]; do
        if curl --http1.1 -fsSL --connect-timeout 20 --max-time "${attempt_timeout}" \
            --continue-at - "${GITHUB_CURL_HEADERS[@]}" -o "${dest}" "${url}"; then
            [ -s "${dest}" ] && return 0
        fi
        attempt=$((attempt + 1))
        if [ "${attempt}" -le "${max_attempts}" ]; then
            log "download interrupted, resume attempt ${attempt}/${max_attempts}" >&2
            sleep 3
        fi
    done
    return 1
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

download_release_asset() {
    local pattern="$1"
    local dest_dir="$2"
    local tag release_file asset_name asset_url
    tag="${RELEASE_TAG}"
    release_file="${TMPDIR:-/tmp}/eps-github-release-${tag}.$$.json"
    github_get -o "${release_file}" "${GITHUB_API}/repos/${GITHUB_REPO}/releases/tags/${tag}"
    IFS=$'\t' read -r asset_name asset_url < <(python3 - "$release_file" "$pattern" <<'PY'
import fnmatch
import json
import sys
path, pattern = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    doc = json.load(f)
for item in doc.get("assets", []):
    name = item.get("name") or ""
    if fnmatch.fnmatch(name, pattern):
        print(name + "\t" + (item.get("browser_download_url") or ""))
        sys.exit(0)
print("\t")
PY
)
    [ -n "${asset_name}" ] && [ -n "${asset_url}" ] || die "asset not found in ${tag}: ${pattern}"
    mkdir -p "${dest_dir}"
    log "download ${tag}/${asset_name}" >&2
    github_header_args "application/octet-stream"
    if ! download_url_resumable "${asset_url}" "${dest_dir}/${asset_name}.tmp"; then
        die "download failed after retries: ${tag}/${asset_name}"
    fi
    mv "${dest_dir}/${asset_name}.tmp" "${dest_dir}/${asset_name}"
    echo "${dest_dir}/${asset_name}"
}

refresh_deploy_scripts() {
    local name target
    for name in eps-github-common.sh publish-github.sh update-github.sh install-github.sh; do
        target="${EPS_HOME}/bin/${name}"
        log "refresh deploy script: ${name}"
        github_header_args "application/vnd.github.raw+json"
        curl -fsSL --connect-timeout 20 --retry 5 --retry-delay 2 --retry-all-errors \
            "${GITHUB_CURL_HEADERS[@]}" \
            -o "${target}.tmp" \
            "${GITHUB_API}/repos/${GITHUB_REPO}/contents/scripts/${name}?ref=${GITHUB_BRANCH}"
        mv "${target}.tmp" "${target}"
        chmod +x "${target}"
    done
}

need_cmd curl
need_cmd python3
need_cmd tar
case "$(uname -m)" in
    arm64|aarch64) ;;
    *) die "eps-current environment is macOS arm64 only; current architecture: $(uname -m)" ;;
esac
ensure_eps_home

if [ -n "${GITHUB_TOKEN:-}" ] && [ ! -f "${EPS_HOME}/config/github.env" ]; then
    cat > "${EPS_HOME}/config/github.env" <<EOF
GITHUB_REPO=${GITHUB_REPO}
GITHUB_TOKEN=${GITHUB_TOKEN}
EOF
    chmod 600 "${EPS_HOME}/config/github.env"
fi

ENV_ASSET="$(download_release_asset "eps-env-*.tar.gz" "${EPS_HOME}/cache/downloads")"
if ! tar -tzf "${ENV_ASSET}" >/dev/null; then
    rm -f "${ENV_ASSET}"
    die "invalid or incomplete environment package: ${ENV_ASSET}"
fi
log "extract env package to ${EPS_HOME}"
tar -xzf "${ENV_ASSET}" -C "${EPS_HOME}"
refresh_deploy_scripts

if [ -n "${GITHUB_TOKEN:-}" ] && [ ! -f "${EPS_HOME}/config/github.env" ]; then
    cat > "${EPS_HOME}/config/github.env" <<EOF
GITHUB_REPO=${GITHUB_REPO}
GITHUB_TOKEN=${GITHUB_TOKEN}
EOF
    chmod 600 "${EPS_HOME}/config/github.env"
fi

if [ -x "${EPS_HOME}/bin/update-github.sh" ]; then
    "${EPS_HOME}/bin/update-github.sh" --only app
    if [ -x "${EPS_HOME}/bin/bootstrap-env.sh" ]; then
        "${EPS_HOME}/bin/bootstrap-env.sh" install-offline
    fi
    "${EPS_HOME}/bin/update-github.sh" --only pool-hotel
    "${EPS_HOME}/bin/update-github.sh" --only pool-name
    "${EPS_HOME}/bin/stop-all.sh" || true
    "${EPS_HOME}/bin/start-all.sh"
else
    die "update-github.sh not found after env install"
fi

log "done: http://127.0.0.1:18080/web/eps/reservoir/dashboard"
