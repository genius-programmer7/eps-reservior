#!/usr/bin/env bash
set -euo pipefail

EPS_HOME="${EPS_HOME:-/opt/eps-reservoir}"
BACKUP_DIR="${BACKUP_DIR:-$EPS_HOME/backup/$(date +%Y%m%d%H%M%S)}"

mkdir -p "$BACKUP_DIR"
echo "[TODO] backup placeholder: $BACKUP_DIR"
echo "后续实现：备份 jar、MySQL EPS 表、Redis 游标 key，并生成 manifest/checksum。"

