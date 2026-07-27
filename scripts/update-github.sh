#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "${SCRIPT_DIR}/eps-github-common.sh"

ONLY=""
RESTART=0
MODE="replace"
APP_BACKUP=""

usage() {
    cat <<EOF
Usage:
  ${0} --only app|env|pool-hotel|pool-name [--restart]
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --only) ONLY="$2"; shift 2 ;;
        --restart) RESTART=1; shift ;;
        --mode) MODE="$2"; shift 2 ;;
        -h|--help|help) usage; exit 0 ;;
        *) die "unknown arg: $1" ;;
    esac
done

need_cmd curl
need_cmd python3
need_cmd gzip
need_cmd tar
ensure_dir "${RELEASE_DIR}/download"
ensure_dir "${EPS_HOME}/backup/app"
ensure_dir "${EPS_HOME}/backup/mysql"

download_env() {
    local tag="${RELEASE_TAG}" dest="${RELEASE_DIR}/download/eps-env.tar.gz"
    download_asset_pattern "${tag}" 'eps-env-*.tar.gz' "${dest}" || die "environment asset not found: ${tag}"
    if ! tar -tzf "${dest}" >/dev/null; then
        rm -f "${dest}"
        die "invalid or incomplete environment asset: ${tag}"
    fi
    tar -xzf "${dest}" -C "${EPS_HOME}"
    log "applied environment: ${tag}"
}

download_app() {
    local tag="${RELEASE_TAG}" dest="${RELEASE_DIR}/download/${APP_NAME}.jar" target="${APP_DIR}/target/${APP_NAME}.jar"
    download_asset_pattern "${tag}" "${APP_NAME}.jar" "${dest}" || die "Jar asset not found: ${tag}"
    ensure_dir "$(dirname "${target}")"
    if [ -s "${target}" ]; then
        APP_BACKUP="${EPS_HOME}/backup/app/${APP_NAME}-$(date '+%Y%m%d-%H%M%S').jar"
        cp "${target}" "${APP_BACKUP}"
    fi
    cp "${dest}" "${target}"
    log "applied Jar: ${tag}"
    if [ "${RESTART}" = "1" ]; then
        [ -x "${EPS_HOME}/bin/stop-all.sh" ] && [ -x "${EPS_HOME}/bin/start-all.sh" ] || die "start/stop scripts not found"
        "${EPS_HOME}/bin/stop-all.sh" || true
        if ! "${EPS_HOME}/bin/start-all.sh"; then
            [ -s "${APP_BACKUP}" ] && cp "${APP_BACKUP}" "${target}"
            "${EPS_HOME}/bin/stop-all.sh" || true
            "${EPS_HOME}/bin/start-all.sh" || true
            die "new Jar failed to start; old Jar restored"
        fi
    fi
}

apply_pool() {
    local table="$1" tag="${RELEASE_TAG}"
    local dest="${RELEASE_DIR}/download/${table}.sql.gz"
    download_asset_pattern "${tag}" "mysql-${table}-full*.sql.gz" "${dest}" || die "pool asset not found: ${tag}/${table}"
    if ! gzip -t "${dest}"; then
        rm -f "${dest}"
        die "invalid or incomplete pool asset: ${tag}/${table}"
    fi
    table_exists "${table}" || die "pool table does not exist: ${table}"
    local backup="${EPS_HOME}/backup/mysql/${table}-$(date '+%Y%m%d-%H%M%S').sql.gz"
    mysqldump_exec --single-transaction --quick --skip-lock-tables --default-character-set=utf8mb4 \
        --no-create-info --skip-triggers --complete-insert --replace "${MYSQL_DB}" "${table}" | gzip -c > "${backup}" || true
    log "replace pool: ${table}"
    mysql_exec "${MYSQL_DB}" -e "SET FOREIGN_KEY_CHECKS=0; TRUNCATE TABLE ${table}; SET FOREIGN_KEY_CHECKS=1;"
    gzip -dc "${dest}" | mysql_exec "${MYSQL_DB}"
}

case "${ONLY}" in
    app) download_app ;;
    env) download_env ;;
    pool-hotel) apply_pool eps_reservoir_hotel_rotation ;;
    pool-name) apply_pool eps_reservoir_name_pool ;;
    *) die "--only must be app, env, pool-hotel or pool-name" ;;
esac
