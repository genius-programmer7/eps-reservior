#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EPS_HOME="${EPS_HOME:-/opt/eps-reservoir}"
GITHUB_ENV_FILE="${GITHUB_ENV_FILE:-${EPS_HOME}/config/github.env}"
APP_NAME="${APP_NAME:-eps-reservoir-local}"
APP_DIR="${APP_DIR:-${EPS_HOME}/app/${APP_NAME}}"
RELEASE_DIR="${RELEASE_DIR:-${EPS_HOME}/release}"
RELEASE_TAG="${RELEASE_TAG:-eps-current}"
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_UPLOADS="${GITHUB_UPLOADS:-https://uploads.github.com}"
GITHUB_CONNECT_TIMEOUT="${GITHUB_CONNECT_TIMEOUT:-20}"
GITHUB_MAX_TIME="${GITHUB_MAX_TIME:-7200}"
MYSQL_HOST="${MYSQL_HOST:-127.0.0.1}"
MYSQL_PORT="${MYSQL_PORT:-3307}"
MYSQL_USER="${MYSQL_USER:-root}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-}"
MYSQL_DB="${MYSQL_DB:-eps_reservoir}"

if [ -f "${GITHUB_ENV_FILE}" ]; then
    set -a
    # shellcheck disable=SC1090
    . "${GITHUB_ENV_FILE}"
    set +a
fi
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_UPLOADS="${GITHUB_UPLOADS:-https://uploads.github.com}"
GITHUB_REPO="${GITHUB_REPO:-}"

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "missing command: $1"; }
ensure_dir() { mkdir -p "$1"; }

github_header_args() {
    local accept="${1:-application/vnd.github+json}"
    GITHUB_CURL_HEADERS=(-H "Accept: ${accept}" -H 'X-GitHub-Api-Version: 2022-11-28')
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        GITHUB_CURL_HEADERS+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    fi
}

github_api() {
    local method="$1" url="$2"
    shift 2
    github_header_args
    curl -fsS --connect-timeout "${GITHUB_CONNECT_TIMEOUT}" --max-time "${GITHUB_MAX_TIME}" \
        -X "${method}" "${GITHUB_CURL_HEADERS[@]}" "$@" "${url}"
}

download_url_resumable() {
    local url="$1" dest="$2"
    local attempt=1 max_attempts="${GITHUB_DOWNLOAD_ATTEMPTS:-20}"
    local attempt_timeout="${GITHUB_DOWNLOAD_ATTEMPT_TIMEOUT:-900}"
    ensure_dir "$(dirname "${dest}")"
    while [ "${attempt}" -le "${max_attempts}" ]; do
        if curl --http1.1 -fsSL --connect-timeout "${GITHUB_CONNECT_TIMEOUT}" \
            --max-time "${attempt_timeout}" --continue-at - \
            "${GITHUB_CURL_HEADERS[@]}" -o "${dest}" "${url}"; then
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

json_value() {
    local key="$1" file="$2"
    python3 - "$key" "$file" <<'PY'
import json, sys
key, path = sys.argv[1:3]
with open(path, encoding='utf-8') as stream:
    value = json.load(stream).get(key, '')
print('' if value is None else value)
PY
}

release_file() { echo "${RELEASE_DIR}/github-release-$1.json"; }

get_release() {
    local tag="$1" out
    out="$(release_file "${tag}")"
    ensure_dir "${RELEASE_DIR}"
    if github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases/tags/${tag}" -o "${out}" >/dev/null 2>&1; then
        cat "${out}"
        return 0
    fi
    return 1
}

latest_release_tag() {
    local prefix="$1" out="${RELEASE_DIR}/github-releases.json"
    github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases?per_page=100" -o "${out}" >/dev/null
    python3 - "${out}" "${prefix}" <<'PY'
import json, sys
with open(sys.argv[1], encoding='utf-8') as stream:
    releases = json.load(stream)
for release in releases:
    tag = release.get('tag_name', '')
    if not release.get('draft') and tag.startswith(sys.argv[2]):
        print(tag)
        break
PY
}

download_asset_pattern() {
    local tag="$1" pattern="$2" dest="$3" release_id asset_info asset_name asset_url file out
    file="$(release_file "${tag}")"
    get_release "${tag}" >/dev/null || return 1
    release_id="$(json_value id "${file}")"
    out="${RELEASE_DIR}/github-assets-${release_id}.json"
    github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases/${release_id}/assets?per_page=100" -o "${out}" >/dev/null
    asset_info="$(python3 - "${out}" "${pattern}" <<'PY'
import fnmatch, json, sys
with open(sys.argv[1], encoding='utf-8') as stream:
    for item in json.load(stream):
        if fnmatch.fnmatch(item.get('name', ''), sys.argv[2]):
            print(item.get('name', '') + '\t' + item.get('browser_download_url', ''))
            break
PY
)"
    [ -n "${asset_info}" ] || return 2
    asset_name="${asset_info%%$'\t'*}"
    asset_url="${asset_info#*$'\t'}"
    [ -n "${asset_name}" ] && [ -n "${asset_url}" ] || return 2
    ensure_dir "$(dirname "${dest}")"
    github_header_args 'application/octet-stream'
    if ! download_url_resumable "${asset_url}" "${dest}.tmp"; then
        return 1
    fi
    mv "${dest}.tmp" "${dest}"
}

create_release_payload() {
    python3 - "$1" "$2" "$3" <<'PY'
import json, sys
tag, name, body = sys.argv[1:4]
print(json.dumps({'tag_name': tag, 'name': name, 'body': body, 'draft': False, 'prerelease': False}))
PY
}

ensure_release() {
    local tag="$1" title="${2:-$1}" body="${3:-EPS reservoir asset}"
    local file payload
    file="$(release_file "${tag}")"
    if get_release "${tag}" >/dev/null; then
        json_value id "${file}"
        return
    fi
    [ -n "${GITHUB_TOKEN:-}" ] || die "GITHUB_TOKEN is required"
    payload="$(create_release_payload "${tag}" "${title}" "${body}")"
    github_api POST "${GITHUB_API}/repos/${GITHUB_REPO}/releases" \
        -H 'Content-Type: application/json' -d "${payload}" -o "${file}" >/dev/null
    json_value id "${file}"
}

asset_id_by_name() {
    local release_id="$1" name="$2"
    local out="${RELEASE_DIR}/github-assets-${release_id}.json"
    github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases/${release_id}/assets?per_page=100" -o "${out}" >/dev/null
    python3 - "${out}" "$name" <<'PY'
import json, sys
with open(sys.argv[1], encoding='utf-8') as stream:
    for item in json.load(stream):
        if item.get('name') == sys.argv[2]:
            print(item.get('id', ''))
            break
PY
}

upload_asset() {
    local release_id="$1" file="$2" name="${3:-$(basename "$2")}" asset_id
    [ -s "${file}" ] || die "asset does not exist: ${file}"
    [ -n "${GITHUB_TOKEN:-}" ] || die "GITHUB_TOKEN is required"
    asset_id="$(asset_id_by_name "${release_id}" "${name}")"
    if [ -n "${asset_id}" ]; then
        github_api DELETE "${GITHUB_API}/repos/${GITHUB_REPO}/releases/assets/${asset_id}" >/dev/null
    fi
    github_header_args
    curl -fsS --connect-timeout "${GITHUB_CONNECT_TIMEOUT}" --max-time "${GITHUB_MAX_TIME}" \
        -X POST "${GITHUB_CURL_HEADERS[@]}" -H 'Content-Type: application/octet-stream' \
        --data-binary "@${file}" "${GITHUB_UPLOADS}/repos/${GITHUB_REPO}/releases/${release_id}/assets?name=${name}" >/dev/null
}

download_asset() {
    download_asset_pattern "$1" "$2" "$3"
}

mysql_exec() {
    local db="$1"
    shift
    local bin="${MYSQL_BIN:-${EPS_HOME}/soft/mysql/bin/mysql}"
    [ -x "${bin}" ] || bin="$(command -v mysql || true)"
    [ -n "${bin}" ] || die "mysql not found"
    local args=(--protocol=tcp -h "${MYSQL_HOST}" -P "${MYSQL_PORT}" -u "${MYSQL_USER}")
    [ -n "${MYSQL_PASSWORD}" ] && args+=("-p${MYSQL_PASSWORD}")
    "${bin}" "${args[@]}" "${db}" "$@"
}

mysqldump_exec() {
    local bin="${MYSQLDUMP_BIN:-${EPS_HOME}/soft/mysql/bin/mysqldump}"
    [ -x "${bin}" ] || bin="$(command -v mysqldump || true)"
    [ -n "${bin}" ] || die "mysqldump not found"
    local args=(--protocol=tcp -h "${MYSQL_HOST}" -P "${MYSQL_PORT}" -u "${MYSQL_USER}")
    [ -n "${MYSQL_PASSWORD}" ] && args+=("-p${MYSQL_PASSWORD}")
    "${bin}" "${args[@]}" "$@"
}

table_exists() {
    local table="$1"
    [ "$(mysql_exec "${MYSQL_DB}" -N -e "SELECT COUNT(1) FROM information_schema.tables WHERE table_schema=DATABASE() AND table_name='${table}'")" = "1" ]
}

write_manifest() {
    local output="$1" tag="$2" file="$3"
    python3 - "${output}" "${tag}" "${file}" <<'PY'
import hashlib, json, os, sys
out, tag, path = sys.argv[1:4]
h = hashlib.sha256()
with open(path, 'rb') as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        h.update(chunk)
doc = {'release_tag': tag, 'assets': [{'name': os.path.basename(path), 'sha256': h.hexdigest(), 'bytes': os.path.getsize(path)}]}
with open(out, 'w', encoding='utf-8') as stream:
    json.dump(doc, stream, ensure_ascii=False, indent=2)
PY
}

publish_files() {
    local tag="$1" title="$2"
    shift 2
    local release_id file
    [ "${DRY_RUN:-0}" = "1" ] && { log "DRY_RUN skip ${tag}"; return; }
    release_id="$(ensure_release "${tag}" "${title}" "EPS reservoir ${title}")"
    for file in "$@"; do
        [ -s "${file}" ] && upload_asset "${release_id}" "${file}"
    done
}
