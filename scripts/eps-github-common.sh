#!/usr/bin/env bash

EPS_HOME="${EPS_HOME:-/opt/eps-reservoir}"
APP_NAME="${APP_NAME:-eps-reservoir-local}"
APP_DIR="${APP_DIR:-${EPS_HOME}/app/${APP_NAME}}"
MYSQL_HOST="${MYSQL_HOST:-127.0.0.1}"
MYSQL_PORT="${MYSQL_PORT:-3307}"
MYSQL_DB="${MYSQL_DB:-eps_reservoir}"
MYSQL_USER="${MYSQL_USER:-root}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-}"
REDIS_HOST="${REDIS_HOST:-127.0.0.1}"
REDIS_PORT="${REDIS_PORT:-6379}"
GITHUB_ENV_FILE="${GITHUB_ENV_FILE:-${EPS_HOME}/config/github.env}"
GITHUB_REPO="${GITHUB_REPO:-genius-programmer7/eps-reservior}"
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_UPLOADS="${GITHUB_UPLOADS:-https://uploads.github.com}"
GITHUB_CONNECT_TIMEOUT="${GITHUB_CONNECT_TIMEOUT:-20}"
GITHUB_MAX_TIME="${GITHUB_MAX_TIME:-300}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-${EPS_HOME}/cache/downloads}"
RELEASE_DIR="${RELEASE_DIR:-${EPS_HOME}/release}"

if [ -f "${GITHUB_ENV_FILE}" ]; then
    # shellcheck disable=SC1090
    . "${GITHUB_ENV_FILE}"
fi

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

ensure_dir() {
    mkdir -p "$1"
}

github_header_args() {
    GITHUB_CURL_HEADERS=(-H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        GITHUB_CURL_HEADERS=(-H "Authorization: Bearer ${GITHUB_TOKEN}" "${GITHUB_CURL_HEADERS[@]}")
    fi
}

github_api() {
    local method="$1"
    local url="$2"
    shift 2
    github_header_args
    curl -fsS --connect-timeout "${GITHUB_CONNECT_TIMEOUT}" --max-time "${GITHUB_MAX_TIME}" -X "${method}" "${GITHUB_CURL_HEADERS[@]}" "$@" "${url}"
}

json_value() {
    local expr="$1"
    local file="$2"
    python3 - "$expr" "$file" <<'PY'
import json
import sys
expr, path = sys.argv[1], sys.argv[2]
with open(path, 'r', encoding='utf-8') as f:
    obj = json.load(f)
cur = obj
for part in expr.split('.'):
    if part == '':
        continue
    if isinstance(cur, list):
        cur = cur[int(part)]
    else:
        cur = cur.get(part)
    if cur is None:
        print('')
        sys.exit(0)
print(cur if not isinstance(cur, (dict, list)) else json.dumps(cur, ensure_ascii=False))
PY
}

release_file() {
    local tag="$1"
    echo "${RELEASE_DIR}/github-release-${tag}.json"
}

get_release() {
    local tag="$1"
    local out
    out="$(release_file "${tag}")"
    ensure_dir "$(dirname "${out}")"
    if github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases/tags/${tag}" -o "${out}" >/dev/null 2>&1; then
        echo "${out}"
        return 0
    fi
    rm -f "${out}"
    return 1
}

create_release_payload() {
    local tag="$1"
    local title="$2"
    local body="$3"
    python3 - "$tag" "$title" "$body" <<'PY'
import json
import sys
tag, title, body = sys.argv[1], sys.argv[2], sys.argv[3]
print(json.dumps({
    "tag_name": tag,
    "name": title,
    "body": body,
    "draft": False,
    "prerelease": False
}, ensure_ascii=False))
PY
}

ensure_release() {
    local tag="$1"
    local title="${2:-$1}"
    local body="${3:-EPS reservoir release assets}"
    local file payload
    if file="$(get_release "${tag}")"; then
        json_value id "${file}"
        return 0
    fi
    [ -n "${GITHUB_TOKEN:-}" ] || die "GITHUB_TOKEN is required to create release ${tag}"
    payload="$(create_release_payload "${tag}" "${title}" "${body}")"
    file="$(release_file "${tag}")"
    github_api POST "${GITHUB_API}/repos/${GITHUB_REPO}/releases" \
        -H "Content-Type: application/json" \
        -d "${payload}" \
        -o "${file}" >/dev/null
    json_value id "${file}"
}

asset_id_by_name() {
    local release_id="$1"
    local asset_name="$2"
    local out="${RELEASE_DIR}/github-assets-${release_id}.json"
    ensure_dir "$(dirname "${out}")"
    github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases/${release_id}/assets?per_page=100" -o "${out}" >/dev/null
    python3 - "$out" "$asset_name" <<'PY'
import json
import sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    assets = json.load(f)
for item in assets:
    if item.get('name') == sys.argv[2]:
        print(item.get('id') or '')
        sys.exit(0)
print('')
PY
}

delete_asset_if_exists() {
    local release_id="$1"
    local asset_name="$2"
    local asset_id
    asset_id="$(asset_id_by_name "${release_id}" "${asset_name}")"
    if [ -n "${asset_id}" ]; then
        log "delete old release asset: ${asset_name}"
        github_api DELETE "${GITHUB_API}/repos/${GITHUB_REPO}/releases/assets/${asset_id}" >/dev/null
    fi
}

upload_asset() {
    local release_id="$1"
    local file="$2"
    local asset_name="${3:-$(basename "$file")}"
    [ -s "${file}" ] || die "asset does not exist: ${file}"
    [ -n "${GITHUB_TOKEN:-}" ] || die "GITHUB_TOKEN is required to upload ${asset_name}"
    delete_asset_if_exists "${release_id}" "${asset_name}"
    log "upload release asset: ${asset_name}"
    github_header_args
    curl -fsS --connect-timeout "${GITHUB_CONNECT_TIMEOUT}" --max-time "${GITHUB_MAX_TIME}" -X POST "${GITHUB_CURL_HEADERS[@]}" \
        -H "Content-Type: application/octet-stream" \
        --data-binary @"${file}" \
        "${GITHUB_UPLOADS}/repos/${GITHUB_REPO}/releases/${release_id}/assets?name=${asset_name}" >/dev/null
}

download_asset() {
    local tag="$1"
    local asset_name="$2"
    local dest="$3"
    local release_id asset_id
    ensure_dir "$(dirname "${dest}")"
    if ! get_release "${tag}" >/dev/null; then
        return 1
    fi
    release_id="$(json_value id "$(release_file "${tag}")")"
    asset_id="$(asset_id_by_name "${release_id}" "${asset_name}")"
    [ -n "${asset_id}" ] || return 2
    log "download release asset: ${tag}/${asset_name}"
    github_header_args
    curl -fsSL --connect-timeout "${GITHUB_CONNECT_TIMEOUT}" --max-time "${GITHUB_MAX_TIME}" "${GITHUB_CURL_HEADERS[@]}" \
        -H "Accept: application/octet-stream" \
        -o "${dest}.tmp" \
        "${GITHUB_API}/repos/${GITHUB_REPO}/releases/assets/${asset_id}"
    mv "${dest}.tmp" "${dest}"
}

latest_release_tag() {
    local prefix="$1"
    local out="${RELEASE_DIR}/github-releases.json"
    ensure_dir "$(dirname "${out}")"
    github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases?per_page=100" -o "${out}" >/dev/null
    python3 - "$out" "$prefix" <<'PY'
import json
import sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    releases = json.load(f)
prefix = sys.argv[2]
for item in releases:
    tag = item.get('tag_name') or ''
    if tag.startswith(prefix):
        print(tag)
        sys.exit(0)
print('')
PY
}

release_asset_names() {
    local tag="$1"
    local release_id out
    get_release "${tag}" >/dev/null || die "release not found: ${tag}"
    release_id="$(json_value id "$(release_file "${tag}")")"
    out="${RELEASE_DIR}/github-assets-${release_id}.json"
    github_api GET "${GITHUB_API}/repos/${GITHUB_REPO}/releases/${release_id}/assets?per_page=100" -o "${out}" >/dev/null
    python3 - "$out" <<'PY'
import json
import sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    assets = json.load(f)
for item in assets:
    name = item.get('name') or ''
    if name:
        print(name)
PY
}

sha256_file() {
    shasum -a 256 "$1" | awk '{print $1}'
}

write_checksums() {
    local output="$1"
    shift
    : > "${output}"
    local file
    for file in "$@"; do
        [ -s "${file}" ] || continue
        printf '%s  %s\n' "$(sha256_file "${file}")" "$(basename "${file}")" >> "${output}"
    done
}

verify_checksum_file() {
    local checksum="$1"
    local file="$2"
    [ -z "${checksum}" ] && return 0
    local actual
    actual="$(sha256_file "${file}")"
    [ "${actual}" = "${checksum}" ] || die "checksum mismatch: ${file}, expected=${checksum}, actual=${actual}"
}

mysql_bin() {
    if [ -x "${EPS_HOME}/soft/mysql/bin/mysql" ]; then
        echo "${EPS_HOME}/soft/mysql/bin/mysql"
    else
        command -v mysql || die "mysql client not found"
    fi
}

mysqldump_bin() {
    if [ -x "${EPS_HOME}/soft/mysql/bin/mysqldump" ]; then
        echo "${EPS_HOME}/soft/mysql/bin/mysqldump"
    else
        command -v mysqldump || die "mysqldump not found"
    fi
}

redis_cli_bin() {
    if [ -x "${EPS_HOME}/soft/redis/src/redis-cli" ]; then
        echo "${EPS_HOME}/soft/redis/src/redis-cli"
    else
        command -v redis-cli || die "redis-cli not found"
    fi
}

mysql_args() {
    printf '%s\n' --protocol=tcp -h"${MYSQL_HOST}" -P"${MYSQL_PORT}" -u"${MYSQL_USER}"
    if [ -n "${MYSQL_PASSWORD}" ]; then
        printf '%s\n' "-p${MYSQL_PASSWORD}"
    fi
}

mysql_exec() {
    local args=()
    while IFS= read -r arg; do args+=("${arg}"); done < <(mysql_args)
    "$(mysql_bin)" "${args[@]}" "$@"
}

mysqldump_exec() {
    local args=()
    while IFS= read -r arg; do args+=("${arg}"); done < <(mysql_args)
    "$(mysqldump_bin)" "${args[@]}" "$@"
}

table_exists() {
    local table="$1"
    mysql_exec -N -B -e "SELECT COUNT(1) FROM information_schema.tables WHERE table_schema='${MYSQL_DB}' AND table_name='${table}'" 2>/dev/null | grep -q '^1$'
}

column_exists() {
    local table="$1"
    local column="$2"
    mysql_exec -N -B -e "SELECT COUNT(1) FROM information_schema.columns WHERE table_schema='${MYSQL_DB}' AND table_name='${table}' AND column_name='${column}'" 2>/dev/null | grep -q '^1$'
}

date_bounds() {
    local day="$1"
    python3 - "$day" <<'PY'
from datetime import datetime, timedelta
import sys
d = datetime.strptime(sys.argv[1], '%Y%m%d')
print(d.strftime('%Y-%m-%d 00:00:00'))
print((d + timedelta(days=1)).strftime('%Y-%m-%d 00:00:00'))
PY
}

date_minus() {
    local day="$1"
    local delta="$2"
    python3 - "$day" "$delta" <<'PY'
from datetime import datetime, timedelta
import sys
d = datetime.strptime(sys.argv[1], '%Y%m%d') - timedelta(days=int(sys.argv[2]))
print(d.strftime('%Y%m%d'))
PY
}

table_day_where() {
    local table="$1"
    local day="$2"
    local start end
    start="$(date_bounds "${day}" | sed -n '1p')"
    end="$(date_bounds "${day}" | sed -n '2p')"
    if column_exists "${table}" task_id; then
        echo "task_id='${day}'"
    elif column_exists "${table}" execute_time; then
        echo "execute_time >= '${start}' AND execute_time < '${end}'"
    elif column_exists "${table}" create_time; then
        echo "create_time >= '${start}' AND create_time < '${end}'"
    else
        echo ""
    fi
}

ensure_eps_home_writable() {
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
}
