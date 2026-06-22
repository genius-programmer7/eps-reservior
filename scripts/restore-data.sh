#!/usr/bin/env bash
set -euo pipefail

EPS_HOME="${EPS_HOME:-/opt/eps-reservoir}"
BACKUP_DIR="${1:-}"

if [[ -z "$BACKUP_DIR" ]]; then
  echo "Usage: restore-data.sh <backup-dir>"
  exit 1
fi

echo "[TODO] restore placeholder: $BACKUP_DIR"
echo "后续实现：停止应用，恢复 MySQL/Redis 数据，再启动应用。"

