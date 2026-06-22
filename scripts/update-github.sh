#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "${SCRIPT_DIR}/eps-github-common.sh"

PROFILE=""
ONLY=""
DAY="$(date '+%Y%m%d')"
MODE="${MODE:-replace}"
TRUNCATED_TABLES_FILE="${TMPDIR:-/tmp}/eps-update-truncated.$$"
trap 'rm -f "${TRUNCATED_TABLES_FILE}"' EXIT

usage() {
    cat <<EOF
Usage:
  $0 --profile init|data|app
  $0 --only app|env|redis|mysql.<table>|mysql-base|mysql-day [--date yyyyMMdd]

Env:
  EPS_HOME=${EPS_HOME}
  GITHUB_REPO=${GITHUB_REPO}
  ENV_TAG=env-v...
  APP_TAG=app-v...
  DATA_TAG=data-v...
  MODE=replace|append
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --profile)
            PROFILE="${2:-}"
            shift 2
            ;;
        --only)
            ONLY="${2:-}"
            shift 2
            ;;
        --date)
            DAY="${2:-}"
            shift 2
            ;;
        -h|--help|help)
            usage
            exit 0
            ;;
        *)
            die "unknown arg: $1"
            ;;
    esac
done

need_cmd curl
need_cmd python3
need_cmd gzip
need_cmd tar
need_cmd shasum

ensure_eps_home_writable
ensure_dir "${DOWNLOAD_DIR}"
ensure_dir "${EPS_HOME}/backup/app"
ensure_dir "${EPS_HOME}/backup/mysql"
ensure_dir "${EPS_HOME}/backup/redis"

resolve_tag() {
    local explicit="$1"
    local prefix="$2"
    if [ -n "${explicit}" ]; then
        echo "${explicit}"
        return
    fi
    local tag
    tag="$(latest_release_tag "${prefix}")"
    [ -n "${tag}" ] || die "no release found by prefix: ${prefix}"
    echo "${tag}"
}

download_all_assets() {
    local tag="$1"
    local dir="${DOWNLOAD_DIR}/${tag}"
    rm -rf "${dir}"
    mkdir -p "${dir}"
    local name
    while IFS= read -r name; do
        [ -n "${name}" ] || continue
        download_asset "${tag}" "${name}" "${dir}/${name}"
    done < <(release_asset_names "${tag}")
    echo "${dir}"
}

backup_table() {
    local table="$1"
    if ! table_exists "${table}"; then
        return
    fi
    local out="${EPS_HOME}/backup/mysql/${table}-$(date '+%Y%m%d-%H%M%S').sql.gz"
    log "backup mysql table: ${table}"
    mysqldump_exec --single-transaction --quick --skip-lock-tables --default-character-set=utf8mb4 \
        --no-create-info --skip-triggers --complete-insert --replace \
        "${MYSQL_DB}" "${table}" | gzip -c > "${out}" || true
}

import_mysql_dump() {
    local file="$1"
    local table="$2"
    [ -s "${file}" ] || return
    local first_replace=0
    if [ "${MODE}" = "replace" ] && ! grep -Fxq "${table}" "${TRUNCATED_TABLES_FILE}" 2>/dev/null; then
        first_replace=1
    fi
    if [ "${first_replace}" = "1" ]; then
        backup_table "${table}"
        log "truncate mysql table: ${table}"
        mysql_exec "${MYSQL_DB}" -e "SET FOREIGN_KEY_CHECKS=0; TRUNCATE TABLE ${table}; SET FOREIGN_KEY_CHECKS=1;"
        echo "${table}" >> "${TRUNCATED_TABLES_FILE}"
    fi
    log "import mysql dump: $(basename "${file}")"
    gzip -dc "${file}" | mysql_exec "${MYSQL_DB}"
}

table_from_asset() {
    local file="$1"
    python3 - "$file" <<'PY'
import os
import re
import sys
name = os.path.basename(sys.argv[1])
name = re.sub(r'^mysql-', '', name)
name = re.sub(r'\.sql\.gz$', '', name)
name = re.sub(r'-full-\d{8}.*$', '', name)
name = re.sub(r'-\d{8}.*$', '', name)
print(name)
PY
}

apply_env() {
    local tag="${ENV_TAG:-}"
    tag="$(resolve_tag "${tag}" "env-v")"
    local dir asset
    dir="$(download_all_assets "${tag}")"
    asset="$(find "${dir}" -maxdepth 1 -type f -name 'eps-env-*.tar.gz' | sort | tail -n 1)"
    [ -s "${asset}" ] || die "env asset not found in ${tag}"
    log "apply env package: ${asset}"
    tar -xzf "${asset}" -C "$(dirname "${EPS_HOME}")"
}

apply_app() {
    local tag="${APP_TAG:-}"
    tag="$(resolve_tag "${tag}" "app-v")"
    local dir asset target
    dir="$(download_all_assets "${tag}")"
    asset="$(find "${dir}" -maxdepth 1 -type f -name "${APP_NAME}.jar" | sort | tail -n 1)"
    [ -s "${asset}" ] || die "app jar asset not found in ${tag}"
    target="${APP_DIR}/target/${APP_NAME}.jar"
    mkdir -p "$(dirname "${target}")"
    if [ -s "${target}" ]; then
        cp "${target}" "${EPS_HOME}/backup/app/${APP_NAME}-$(date '+%Y%m%d-%H%M%S').jar"
    fi
    log "replace app jar: ${target}"
    cp "${asset}" "${target}"
}

apply_redis_file() {
    local file="$1"
    [ -s "${file}" ] || return
    local cli backup
    cli="$(redis_cli_bin)"
    backup="${EPS_HOME}/backup/redis/redis-cursor-$(date '+%Y%m%d-%H%M%S').json.gz"
    log "backup redis cursor: ${backup}"
    python3 - "$cli" "$REDIS_HOST" "$REDIS_PORT" "$backup" <<'PY'
import gzip, json, subprocess, sys
cli, host, port, out = sys.argv[1:5]
def redis(*args):
    return subprocess.check_output([cli, "-h", host, "-p", port, *args], text=True).strip()
keys = []
for pattern in ("eps_reservoir_cursor:*", "eps_reservoir_name_cursor"):
    raw = redis("keys", pattern)
    keys.extend([x for x in raw.splitlines() if x])
doc = {"keys": []}
for key in sorted(set(keys)):
    if redis("type", key) != "hash":
        continue
    arr = redis("hgetall", key).splitlines()
    entries = {arr[i]: arr[i+1] for i in range(0, len(arr) - 1, 2)}
    doc["keys"].append({"key": key, "type": "hash", "ttl": int(redis("ttl", key) or "-1"), "entries": entries})
with gzip.open(out, "wt", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)
PY
    log "import redis cursor: $(basename "${file}")"
    python3 - "$cli" "$REDIS_HOST" "$REDIS_PORT" "$file" "$MODE" <<'PY'
import gzip, json, subprocess, sys
cli, host, port, path, mode = sys.argv[1:6]
def redis(*args):
    subprocess.check_call([cli, "-h", host, "-p", port, *args], stdout=subprocess.DEVNULL)
def redis_out(*args):
    return subprocess.check_output([cli, "-h", host, "-p", port, *args], text=True).strip()
with gzip.open(path, "rt", encoding="utf-8") as f:
    doc = json.load(f)
keys = [item.get("key") for item in doc.get("keys", []) if item.get("key")]
if mode == "replace":
    raw = redis_out("keys", "eps_reservoir_cursor:*")
    for key in [x for x in raw.splitlines() if x] + ["eps_reservoir_name_cursor"]:
        redis("del", key)
for item in doc.get("keys", []):
    key = item.get("key")
    entries = item.get("entries") or {}
    if not key or not entries:
        continue
    args = ["hset", key]
    for k, v in entries.items():
        args.extend([str(k), str(v)])
    redis(*args)
    ttl = int(item.get("ttl") or -1)
    if ttl > 0:
        redis("expire", key, str(ttl))
PY
}

apply_data() {
    local tag="${DATA_TAG:-}"
    tag="$(resolve_tag "${tag}" "data-v")"
    local dir file table
    dir="$(download_all_assets "${tag}")"
    for file in "${dir}"/mysql-*.sql.gz; do
        [ -e "${file}" ] || continue
        table="$(table_from_asset "${file}")"
        [ -n "${table}" ] || continue
        import_mysql_dump "${file}" "${table}"
    done
    file="$(find "${dir}" -maxdepth 1 -type f -name 'redis-cursor-*.json.gz' | sort | tail -n 1)"
    [ -s "${file}" ] && apply_redis_file "${file}"
}

apply_mysql_base() {
    local tag="${DATA_TAG:-}"
    tag="$(resolve_tag "${tag}" "data-base-v")"
    local dir file table
    dir="$(download_all_assets "${tag}")"
    for file in "${dir}"/mysql-*-full-*.sql.gz; do
        [ -e "${file}" ] || continue
        table="$(table_from_asset "${file}")"
        import_mysql_dump "${file}" "${table}"
    done
}

apply_mysql_day() {
    local tag="${DATA_TAG:-}"
    tag="$(resolve_tag "${tag}" "data-day-${DAY}-v")"
    local dir file table
    dir="$(download_all_assets "${tag}")"
    for file in "${dir}"/mysql-*-"${DAY}".sql.gz; do
        [ -e "${file}" ] || continue
        table="$(table_from_asset "${file}")"
        import_mysql_dump "${file}" "${table}"
    done
}

apply_mysql_table() {
    local table="$1"
    local tag="${DATA_TAG:-}"
    tag="$(resolve_tag "${tag}" "data-v")"
    local dir file
    dir="$(download_all_assets "${tag}")"
    file="$(find "${dir}" -maxdepth 1 -type f \( -name "mysql-${table}-full-*.sql.gz" -o -name "mysql-${table}-*.sql.gz" \) | sort | tail -n 1)"
    [ -s "${file}" ] || die "mysql asset not found for table ${table} in ${tag}"
    import_mysql_dump "${file}" "${table}"
}

case "${PROFILE}:${ONLY}" in
    init:)
        apply_env
        apply_app
        # env 包落地后可能才有 bootstrap/start 脚本；jar 先落地，再初始化应用。
        if [ -x "${EPS_HOME}/bin/bootstrap-env.sh" ]; then
            "${EPS_HOME}/bin/bootstrap-env.sh" install-offline
        fi
        apply_data
        if [ -x "${EPS_HOME}/bin/start-all.sh" ]; then
            "${EPS_HOME}/bin/stop-all.sh" || true
            "${EPS_HOME}/bin/start-all.sh"
        fi
        ;;
    data:)
        apply_data
        ;;
    app:)
        apply_app
        ;;
    :env)
        apply_env
        ;;
    :app)
        apply_app
        ;;
    :redis)
        tag="$(resolve_tag "${DATA_TAG:-}" "data")"
        dir="$(download_all_assets "${tag}")"
        file="$(find "${dir}" -maxdepth 1 -type f -name 'redis-cursor-*.json.gz' | sort | tail -n 1)"
        [ -s "${file}" ] || die "redis asset not found in ${tag}"
        apply_redis_file "${file}"
        ;;
    :mysql-base)
        apply_mysql_base
        ;;
    :mysql-day)
        apply_mysql_day
        ;;
    :mysql.*)
        apply_mysql_table "${ONLY#mysql.}"
        ;;
    *)
        usage
        exit 1
        ;;
esac
