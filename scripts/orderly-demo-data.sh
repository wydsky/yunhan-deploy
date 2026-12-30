#!/usr/bin/env bash
# ==============================================================================
#  订单管家（yunhan-orderly）演示数据：一键写入 / 一键清空 / 查看规模
# ------------------------------------------------------------------------------
#  用法（以 deploy 用户运行，禁止 root）：
#    bash scripts/orderly-demo-data.sh seed     # 写入演示数据（先清旧演示数据，可重复执行）
#    bash scripts/orderly-demo-data.sh clear    # 一键清空全部演示数据
#    bash scripts/orderly-demo-data.sh status   # 查看当前演示数据规模
#
#  SQL 文件由 scripts/tools/gen_orderly_demo_sql.py 生成（scripts/sql/orderly-demo-*.sql），
#  统一带 DEMO- 前缀/单据号，日期相对执行当天生成，不占用 biz_sequence。
#  说明：clear 会连带清理挂在 DEMO- 客户 / DEMO- 产品 / DEMO- 单据下的所有业务记录，
#        但不会删除任何非演示数据（手工录入的客户、订单、系统账号与角色等）。
#  通常经 GitHub Actions「Orderly 演示数据」触发（Actions → Run workflow → 选 seed / clear / status）。
# ==============================================================================
set -euo pipefail

ACTION="${1:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

case "$ACTION" in
  seed|clear|status) ;;
  *)
    echo "用法：$0 seed|clear|status" >&2
    exit 1
    ;;
esac

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0 ${ACTION}" >&2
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
DB="${ORDERLY_DB_NAME:-yunhan_orderly}"

if ! printf '%s' "$DB" | grep -qE '^[a-z_][a-z0-9_]*$'; then
  echo "非法库名：${DB}（ORDERLY_DB_NAME 只允许小写字母、数字、下划线）" >&2
  exit 1
fi
if ! docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
  echo "!! 容器 ${PG_CONTAINER} 未运行：请先部署依赖共享 PostgreSQL 的应用" >&2
  exit 1
fi

# 库与应用表都必须已就绪（首次建表由 orderly-api 启动时的版本化迁移完成）
if ! docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d postgres -tAc \
    "SELECT 1 FROM pg_database WHERE datname = '${DB}'" | grep -q 1; then
  echo "!! 数据库 ${DB} 不存在：请先通过 Deploy yunhan-orderly 完成首次部署" >&2
  exit 1
fi

READY="$(docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d "$DB" -tAc \
  "SELECT (to_regclass('public.biz_order') IS NOT NULL AND to_regclass('public.crm_customer') IS NOT NULL)")"
if [ "$READY" != "t" ]; then
  echo "!! 数据库 ${DB} 尚未完成业务建表：请先通过 Deploy yunhan-orderly 部署并等待迁移完成" >&2
  exit 1
fi

SQL_FILE="${ROOT_DIR}/scripts/sql/orderly-demo-${ACTION}.sql"
if [ ! -f "$SQL_FILE" ]; then
  echo "!! 缺少 SQL 文件：${SQL_FILE}（请先运行 Deploy Global Config 同步 scripts/）" >&2
  exit 1
fi

echo "==> 订单管家演示数据：${ACTION}（库=${DB}，容器=${PG_CONTAINER}）"
# SQL 自带 BEGIN/COMMIT，失败即整体回滚；不叠加 --single-transaction 以免嵌套事务告警
docker exec -i "$PG_CONTAINER" psql -U "$PG_USER" -d "$DB" \
  -v ON_ERROR_STOP=1 -X -q -P pager=off < "$SQL_FILE"

case "$ACTION" in
  seed)  echo "==> 完成：演示数据已写入/刷新（重复执行不会累积；DEMO- 前缀）" ;;
  clear) echo "==> 完成：演示数据已全部清空（非演示数据保留）" ;;
  status) echo "==> 完成：以上为当前演示数据规模" ;;
esac
