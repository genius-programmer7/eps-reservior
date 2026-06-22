#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "${SCRIPT_DIR}/eps-github-common.sh"

TYPE="data"
DAY="$(date '+%Y%m%d')"
TAG_SUFFIX="$(date '+%Y%m%d-%H%M')"
KEEP_DAYS="${KEEP_DAYS:-3}"
DRY_RUN="${DRY_RUN:-0}"

BASE_TABLES=(
    eps_local_config
    eps_reservoir_name_pool
    eps_reservoir_hotel_rotation
    eps_reservoir_order_distribution
)

DAILY_TABLES=(
    eps_reservoir_daily_task
    eps_reservoir_task_detail
    eps_reservoir_task_execute_result
    simulate_book_order_ledger
)

usage() {
    cat <<EOF
Usage:
  $0 --type app|env|mysql-base|mysql-day|redis|data|all [--date yyyyMMdd]

Env:
  EPS_HOME=${EPS_HOME}
  GITHUB_REPO=${GITHUB_REPO}
  GITHUB_ENV_FILE=${GITHUB_ENV_FILE}
  DRY_RUN=1              只生成本地发布文件，不上传 GitHub
  KEEP_DAYS=3            data/all 发布时额外导出最近 N 天 daily 表
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --type)
            TYPE="${2:-}"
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

ensure_dir "${RELEASE_DIR}/build"
BUILD_SUFFIX="$(date '+%Y%m%d-%H%M%S')-${TYPE}-$$"
BUILD_DIR="${RELEASE_DIR}/build/${BUILD_SUFFIX}"
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

mysql_dump_table() {
    local table="$1"
    local out="$2"
    local where="${3:-}"
    if ! table_exists "${table}"; then
        log "skip missing table: ${table}"
        return 1
    fi
    log "dump mysql table: ${table}${where:+ where ${where}}"
    if [ -n "${where}" ]; then
        mysqldump_exec --single-transaction --quick --skip-lock-tables --default-character-set=utf8mb4 \
            --no-create-info --skip-triggers --complete-insert --replace \
            --where="${where}" "${MYSQL_DB}" "${table}" | gzip -c > "${out}"
    else
        mysqldump_exec --single-transaction --quick --skip-lock-tables --default-character-set=utf8mb4 \
            --no-create-info --skip-triggers --complete-insert --replace \
            "${MYSQL_DB}" "${table}" | gzip -c > "${out}"
    fi
    [ -s "${out}" ] || die "empty dump: ${out}"
}

publish_files() {
    local tag="$1"
    local title="$2"
    shift 2
    local files=("$@")
    if [ "${DRY_RUN}" = "1" ]; then
        log "DRY_RUN=1 skip upload: ${tag}"
        return
    fi
    local release_id file
    release_id="$(ensure_release "${tag}" "${title}" "EPS reservoir ${title}")"
    for file in "${files[@]}"; do
        [ -s "${file}" ] || continue
        upload_asset "${release_id}" "${file}"
    done
}

write_manifest() {
    local out="$1"
    local release_tag="$2"
    shift 2
    python3 - "$out" "$release_tag" "$GITHUB_REPO" "$@" <<'PY'
import json
import os
import sys
out, tag, repo = sys.argv[1:4]
assets = []
for path in sys.argv[4:]:
    if not os.path.exists(path) or os.path.getsize(path) <= 0:
        continue
    assets.append({
        "name": os.path.basename(path),
        "sha256": os.popen("shasum -a 256 " + repr(path)).read().split()[0],
        "bytes": os.path.getsize(path)
    })
doc = {
    "created_at": os.popen("date '+%Y-%m-%d %H:%M:%S'").read().strip(),
    "repo": repo,
    "release_tag": tag,
    "assets": assets
}
with open(out, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)
PY
}

build_app() {
    local jar="${APP_DIR}/target/${APP_NAME}.jar"
    if [ ! -s "${jar}" ] && [ -s "${EPS_HOME}/app/${APP_NAME}/target/${APP_NAME}.jar" ]; then
        jar="${EPS_HOME}/app/${APP_NAME}/target/${APP_NAME}.jar"
    fi
    [ -s "${jar}" ] || die "jar not found: ${jar}"
    cp "${jar}" "${BUILD_DIR}/${APP_NAME}.jar"
}

build_env() {
    local out="${BUILD_DIR}/eps-env-macos-$(uname -m)-${TAG_SUFFIX}.tar.gz"
    [ -x "${EPS_HOME}/soft/jdk8/bin/java" ] || die "missing JDK: ${EPS_HOME}/soft/jdk8"
    [ -x "${EPS_HOME}/soft/mysql/bin/mysqld" ] || die "missing MySQL: ${EPS_HOME}/soft/mysql"
    [ -x "${EPS_HOME}/soft/redis/src/redis-server" ] || die "missing Redis: ${EPS_HOME}/soft/redis"
    mkdir -p "${EPS_HOME}/bin"
    local github_script
    for github_script in eps-github-common.sh publish-github.sh update-github.sh install-github.sh; do
        if [ -f "${SCRIPT_DIR}/${github_script}" ] && [ "${SCRIPT_DIR}/${github_script}" != "${EPS_HOME}/bin/${github_script}" ]; then
            cp "${SCRIPT_DIR}/${github_script}" "${EPS_HOME}/bin/${github_script}"
            chmod +x "${EPS_HOME}/bin/${github_script}"
        fi
    done
    log "build env package: ${out}"
    (
        cd "${EPS_HOME}"
        COPYFILE_DISABLE=1 tar \
            --exclude './runtime' \
            --exclude './release' \
            --exclude './cache' \
            --exclude './backup' \
            --exclude './package' \
            --exclude './source' \
            --exclude './soft/maven' \
            --exclude './soft/apache-maven-*' \
            --exclude './app/*/target/*.jar' \
            --exclude './config/github.env' \
            -czf "${out}" \
            bin config soft app/*/src/main/resources/application.yml app/*/src/main/resources/db/schema.sql
    )
}

build_mysql_base() {
    local table out
    for table in "${BASE_TABLES[@]}"; do
        out="${BUILD_DIR}/mysql-${table}-full-${DAY}.sql.gz"
        mysql_dump_table "${table}" "${out}" || true
    done
}

build_mysql_day() {
    local d="$1"
    local table where out
    for table in "${DAILY_TABLES[@]}"; do
        where="$(table_day_where "${table}" "${d}")"
        if [ -z "${where}" ]; then
            log "skip daily table without date column: ${table}"
            continue
        fi
        out="${BUILD_DIR}/mysql-${table}-${d}.sql.gz"
        mysql_dump_table "${table}" "${out}" "${where}" || true
    done
}

build_redis() {
    local out="${BUILD_DIR}/redis-cursor-${TAG_SUFFIX}.json.gz"
    local cli
    cli="$(redis_cli_bin)"
    log "dump redis cursor keys: ${out}"
    python3 - "$cli" "$REDIS_HOST" "$REDIS_PORT" "$out" <<'PY'
import gzip
import json
import subprocess
import sys
cli, host, port, out = sys.argv[1:5]
def redis(*args):
    return subprocess.check_output([cli, "-h", host, "-p", port, *args], text=True).strip()
keys = []
for pattern in ("eps_reservoir_cursor:*", "eps_reservoir_name_cursor"):
    raw = redis("keys", pattern)
    keys.extend([x for x in raw.splitlines() if x])
snapshot = {"keys": []}
for key in sorted(set(keys)):
    typ = redis("type", key)
    if typ != "hash":
        continue
    ttl = int(redis("ttl", key) or "-1")
    entries_raw = redis("hgetall", key).splitlines()
    entries = {}
    for i in range(0, len(entries_raw), 2):
        if i + 1 < len(entries_raw):
            entries[entries_raw[i]] = entries_raw[i + 1]
    snapshot["keys"].append({"key": key, "type": typ, "ttl": ttl, "entries": entries})
with gzip.open(out, "wt", encoding="utf-8") as f:
    json.dump(snapshot, f, ensure_ascii=False, indent=2)
PY
}

publish_group() {
    local tag="$1"
    local title="$2"
    local manifest="${BUILD_DIR}/manifest.json"
    local checksums="${BUILD_DIR}/checksums.txt"
    local assets
    assets=("${BUILD_DIR}"/*)
    write_manifest "${manifest}" "${tag}" "${assets[@]}"
    assets=("${BUILD_DIR}"/*)
    write_checksums "${checksums}" "${assets[@]}"
    assets=("${BUILD_DIR}"/*)
    publish_files "${tag}" "${title}" "${assets[@]}"
    log "local release files: ${BUILD_DIR}"
}

case "${TYPE}" in
    app)
        build_app
        publish_group "app-v${TAG_SUFFIX}" "app-v${TAG_SUFFIX}"
        ;;
    env)
        build_env
        publish_group "env-v${TAG_SUFFIX}" "env-v${TAG_SUFFIX}"
        ;;
    mysql-base)
        build_mysql_base
        publish_group "data-base-v${TAG_SUFFIX}" "data-base-v${TAG_SUFFIX}"
        ;;
    mysql-day)
        build_mysql_day "${DAY}"
        publish_group "data-day-${DAY}-v${TAG_SUFFIX}" "data-day-${DAY}-v${TAG_SUFFIX}"
        ;;
    redis)
        build_redis
        publish_group "redis-v${TAG_SUFFIX}" "redis-v${TAG_SUFFIX}"
        ;;
    data)
        build_mysql_base
        i=0
        while [ "${i}" -lt "${KEEP_DAYS}" ]; do
            build_mysql_day "$(date_minus "${DAY}" "${i}")"
            i=$((i + 1))
        done
        build_redis
        publish_group "data-v${TAG_SUFFIX}" "data-v${TAG_SUFFIX}"
        ;;
    all)
        build_env
        build_app
        build_mysql_base
        i=0
        while [ "${i}" -lt "${KEEP_DAYS}" ]; do
            build_mysql_day "$(date_minus "${DAY}" "${i}")"
            i=$((i + 1))
        done
        build_redis
        publish_group "full-v${TAG_SUFFIX}" "full-v${TAG_SUFFIX}"
        ;;
    *)
        usage
        exit 1
        ;;
esac
