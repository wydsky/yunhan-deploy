#!/usr/bin/env bash
# ==============================================================================
#  回滚到上一个版本（或指定 tag）——由 GitHub Actions 的 Rollback workflow 调用
#  用法：./scripts/rollback.sh <app> [tag]        ← deploy 用户，禁止 root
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

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请使用部署用户（deploy）或通过 Actions 的 Rollback workflow" >&2
  exit 1
fi

if [ -z "$APP" ]; then
  echo "用法：$0 <app> [tag]" >&2
  exit 1
fi
if ! printf '%s' "$APP" | grep -qE '^[a-z0-9][a-z0-9-]*$'; then
  echo "非法应用名：${APP}（只能用小写字母、数字、连字符；可用应用见 apps.conf）" >&2
  exit 1
fi

if [ -z "$TARGET_TAG" ]; then
  if [ ! -f "state/${APP}.previous" ]; then
    echo "没有可回滚的上一版本（state/${APP}.previous 不存在），请指定 tag：$0 $APP <tag>" >&2
    exit 1
  fi
  TARGET_TAG="$(cat "state/${APP}.previous")"
fi

echo "==> 回滚 ${APP} -> ${TARGET_TAG}"
exec "$ROOT_DIR/scripts/deploy.sh" "$APP" "$TARGET_TAG"
