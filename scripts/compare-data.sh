#!/usr/bin/env bash
set -euo pipefail

SOURCE_URL="${1:-}"

if [[ -z "$SOURCE_URL" ]]; then
  echo "Usage: compare-data.sh <bridge-base-url>"
  exit 1
fi

echo "[TODO] compare placeholder: $SOURCE_URL"
echo "后续实现：对比本地和远端 row count、max operate_time、关键金额汇总、抽样 checksum。"

