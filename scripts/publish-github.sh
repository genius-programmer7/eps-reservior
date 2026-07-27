#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "${SCRIPT_DIR}/eps-github-common.sh"

TYPE="app"
TABLE=""
DRY_RUN="${DRY_RUN:-0}"
TAG_SUFFIX="$(date '+%Y%m%d-%H%M%S')"
BUILD_DIR="${RELEASE_DIR}/build/${TAG_SUFFIX}-$$"

usage() {
    cat <<EOF
Usage:
  ${0} --type app-build|app|env|pool-hotel|pool-name [--table table]
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --type) TYPE="$2"; shift 2 ;;
        --table) TABLE="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help|help) usage; exit 0 ;;
        *) die "unknown arg: $1" ;;
    esac
done

need_cmd curl
need_cmd python3
need_cmd gzip
need_cmd tar
need_cmd shasum
ensure_dir "${BUILD_DIR}"

build_app_source() {
    local source_dir="${APP_SOURCE_DIR:-}"
    local mvn_cmd
    if [ -z "${source_dir}" ]; then
        for source_dir in "${HOME}/Documents/workspace/eps-reservoir-local" "${SCRIPT_DIR}/.."; do
            [ -f "${source_dir}/pom.xml" ] && break
        done
    fi
    [ -f "${source_dir}/pom.xml" ] || die "source directory not found; set APP_SOURCE_DIR"
    mvn_cmd="${MAVEN_CMD:-}"
    [ -n "${mvn_cmd}" ] || mvn_cmd="$(command -v mvn || true)"
    [ -n "${mvn_cmd}" ] || die "mvn not found"
    log "build source: ${source_dir}"
    (cd "${source_dir}" && "${mvn_cmd}" -DskipTests -Dmaven.test.skip=true package)
    local jar="${source_dir}/target/${APP_NAME}.jar"
    [ -s "${jar}" ] || die "built Jar not found: ${jar}"
    ensure_dir "${APP_DIR}/target"
    cp "${jar}" "${APP_DIR}/target/${APP_NAME}.jar"
    log "replace local Jar: ${APP_DIR}/target/${APP_NAME}.jar"
}

build_env() {
    local output="${BUILD_DIR}/eps-env-macos-$(uname -m).tar.gz"
    [ -d "${EPS_HOME}/soft" ] || die "missing EPS_HOME/soft"
    log "build environment package" >&2
    (
        cd "${EPS_HOME}"
        COPYFILE_DISABLE=1 tar \
            --exclude './runtime' --exclude './release' --exclude './cache' \
            --exclude './backup' --exclude './package' --exclude './source' \
            --exclude './soft/maven' --exclude './soft/apache-maven-*' \
            --exclude './app/*/target/*.jar' --exclude './config/github.env' \
            --exclude './config/eps_local_config.sql' \
            -czf "${output}" bin config deploy soft \
            app/*/src/main/resources/application.yml app/*/src/main/resources/db/schema.sql
    )
    echo "${output}"
}

dump_pool() {
    local table="$1" output="$2"
    table_exists "${table}" || die "pool table does not exist: ${table}"
    log "dump pool: ${table}"
    mysqldump_exec --single-transaction --quick --skip-lock-tables --default-character-set=utf8mb4 \
        --no-create-info --skip-triggers --skip-add-locks --complete-insert --replace \
        "${MYSQL_DB}" "${table}" | gzip -c > "${output}"
    [ -s "${output}" ] || die "empty pool dump: ${table}"
}

publish_app() {
    local jar="${APP_DIR}/target/${APP_NAME}.jar"
    [ -s "${jar}" ] || die "Jar not found: ${jar}"
    local manifest="${BUILD_DIR}/manifest.json"
    cp "${jar}" "${BUILD_DIR}/${APP_NAME}.jar"
    write_manifest "${manifest}" "${RELEASE_TAG}" "${BUILD_DIR}/${APP_NAME}.jar"
    publish_files "${RELEASE_TAG}" "EPS Reservoir Current" "${BUILD_DIR}/${APP_NAME}.jar" "${manifest}"
    log "published ${RELEASE_TAG}: app"
}

publish_env() {
    local package
    package="$(build_env)"
    publish_files "${RELEASE_TAG}" "EPS Reservoir Current" "${package}"
    log "published ${RELEASE_TAG}: env"
}

publish_pool() {
    local table="$1" title="$2"
    local output="${BUILD_DIR}/mysql-${table}-full.sql.gz"
    dump_pool "${table}" "${output}"
    publish_files "${RELEASE_TAG}" "EPS Reservoir Current" "${output}"
    log "published ${RELEASE_TAG}: ${title}"
}

case "${TYPE}" in
    app-build) build_app_source ;;
    app) publish_app ;;
    env) publish_env ;;
    pool-hotel)
        [ -z "${TABLE}" ] || [ "${TABLE}" = "eps_reservoir_hotel_rotation" ] || die "pool-hotel only supports eps_reservoir_hotel_rotation"
        publish_pool eps_reservoir_hotel_rotation "Hotel Pool"
        ;;
    pool-name)
        [ -z "${TABLE}" ] || [ "${TABLE}" = "eps_reservoir_name_pool" ] || die "pool-name only supports eps_reservoir_name_pool"
        publish_pool eps_reservoir_name_pool "Name Pool"
        ;;
    *) die "unsupported type: ${TYPE}" ;;
esac
