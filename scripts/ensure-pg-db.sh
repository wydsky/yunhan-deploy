#!/usr/bin/env bash
# ==============================================================================
#  确保共享 PostgreSQL 中存在指定空库（幂等；只建库，不建表）
# ------------------------------------------------------------------------------
#  用法：bash scripts/ensure-pg-db.sh <db-name>     ← 以 deploy 用户运行，禁止 root
#  示例：bash scripts/ensure-pg-db.sh yunhan_orderly
#
#  用途：新应用首次上线前创建自己的空库；表结构与初始数据由应用自身的版本化
#        迁移负责（例如 yunhan-orderly 以 YUNHAN_DATABASE__AUTO_MIGRATE=true 启动）。
#  安全性：库名只允许 [a-z_][a-z0-9_]*；仅在库不存在时执行 CREATE DATABASE，
#          已存在的库不做任何改动。
# ==============================================================================
set -euo pipefail

DB="${1:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0 ${DB:-<db-name>}" >&2
  exit 1
fi
if [ -z "$DB" ]; then
  echo "用法：$0 <db-name>" >&2
  exit 1
fi
if ! printf '%s' "$DB" | grep -qE '^[a-z_][a-z0-9_]*$'; then
  echo "非法库名：${DB}（只允许小写字母、数字、下划线，且不以数字开头）" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "当前用户（$(id -un)）无权访问 Docker：需加入 docker 组（bootstrap.sh 已处理）" >&2
  exit 1
fi
if [ ! -f .env ]; then
  echo "缺少 $ROOT_DIR/.env" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

PG_CONTAINER="${POSTGRES_CONTAINER:-yunhan-postgres}"
PG_USER="${POSTGRES_USER:-yunhan}"

if ! docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
  echo "!! 容器 ${PG_CONTAINER} 未运行：请先部署任一依赖共享 PostgreSQL 的应用（yunhan-admin / yunhan-spar）" >&2
  exit 1
fi

if docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d postgres -tAc \
    "SELECT 1 FROM pg_database WHERE datname = '${DB}'" | grep -q 1; then
  echo "==> 数据库 ${DB} 已存在，跳过"
  exit 0
fi

echo "==> 创建空库 ${DB}（owner=${PG_USER}）"
docker exec "$PG_CONTAINER" psql -v ON_ERROR_STOP=1 -U "$PG_USER" -d postgres \
  -c "CREATE DATABASE \"${DB}\" OWNER \"${PG_USER}\""
echo "==> 完成：${DB}（表结构与种子由应用迁移负责）"
