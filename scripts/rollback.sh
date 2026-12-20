#!/usr/bin/env bash
# ==============================================================================
#  回滚到上一个版本（或指定 tag）
#  用法：sudo ./scripts/rollback.sh <app> [tag]
#  不传 tag 时回滚到 state/<app>.previous
#
#  注意：回滚本身也是一次部署，会把 current / previous 互换；
#        再执行一次 rollback 会切回原版本。
# ==============================================================================
set -euo pipefail

APP="${1:-}"
TARGET_TAG="${2:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 sudo 运行：sudo $0 ${APP:-<app>}" >&2
  exit 1
fi

if [ -z "$APP" ]; then
  echo "用法：sudo $0 <app> [tag]" >&2
  exit 1
fi

if [ -z "$TARGET_TAG" ]; then
  if [ ! -f "state/${APP}.previous" ]; then
    echo "没有可回滚的上一版本（state/${APP}.previous 不存在），请手动指定 tag：sudo $0 $APP <tag>" >&2
    exit 1
  fi
  TARGET_TAG="$(cat "state/${APP}.previous")"
fi

echo "==> 回滚 ${APP} -> ${TARGET_TAG}"
exec "$ROOT_DIR/scripts/deploy.sh" "$APP" "$TARGET_TAG"
