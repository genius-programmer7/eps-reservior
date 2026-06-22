#!/usr/bin/env bash
set -euo pipefail

EPS_HOME="${EPS_HOME:-/opt/eps-reservoir}"
MANIFEST="${MANIFEST:-$EPS_HOME/release/manifests/manifest-latest.json}"

usage() {
  cat <<'EOF'
Usage:
  update.sh --profile init
  update.sh --profile data
  update.sh --only app.jar
  update.sh --only redis.cursor
  update.sh --only mysql.name_pool

Environment:
  EPS_HOME=/opt/eps-reservoir
  MANIFEST=/opt/eps-reservoir/release/manifests/manifest-latest.json
EOF
}

if [[ $# -lt 2 ]]; then
  usage
  exit 1
fi

echo "[TODO] update runner placeholder"
echo "EPS_HOME=$EPS_HOME"
echo "MANIFEST=$MANIFEST"
echo "ARGS=$*"
echo
echo "后续实现：读取 manifest，按 --profile/--only 下载组件、校验 sha256、备份、导入或替换。"

