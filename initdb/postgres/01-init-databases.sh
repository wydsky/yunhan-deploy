#!/usr/bin/env bash
# ==============================================================================
#  共享 PostgreSQL 首次初始化（仅在数据卷为空时由容器入口执行一次）
# ------------------------------------------------------------------------------
#  执行顺序：
#    1) 把 sql/admin/*.sql 导入 ${ADMIN_DB_NAME}（容器创建时已存在）
#    2) 创建 ${SPAR_DB_NAME}，再把 sql/spar/*.sql 导入
#    3) 创建空库 ${ORDERLY_DB_NAME}（不导入 SQL：表结构与种子由 yunhan-orderly 启动时的
#       版本化迁移自动生成，见 docker-compose.yml 的 YUNHAN_DATABASE__AUTO_MIGRATE=true）
#
#  注：本脚本只在 /var/lib/postgresql/data 为空时运行。数据卷已有数据后，
#      修改本脚本或 SQL 都不会生效，请走各自的迁移/手工 SQL。
# ==============================================================================
set -euo pipefail

ADMIN_DB="${ADMIN_DB_NAME:-${POSTGRES_DB:-yunhan_admin}}"
SPAR_DB="${SPAR_DB_NAME:-yunhan_spar}"
ORDERLY_DB="${ORDERLY_DB_NAME:-yunhan_orderly}"
SQL_DIR="/docker-entrypoint-initdb.d/sql"

run_sql_dir() {
  local db="$1"
  local dir="$2"
  local f
  for f in "${dir}"/*.sql; do
    [ -f "$f" ] || continue
    echo ">> [initdb] ${db} <- $(basename "$f")"
    psql -v ON_ERROR_STOP=1 -q --username "$POSTGRES_USER" --dbname "$db" -f "$f"
  done
}

# 1) yunhan-admin
run_sql_dir "$ADMIN_DB" "${SQL_DIR}/admin"

# 2) yunhan-spar：先建库再导入
if ! psql -q --username "$POSTGRES_USER" --dbname postgres -tAc \
    "SELECT 1 FROM pg_database WHERE datname = '${SPAR_DB}'" | grep -q 1; then
  echo ">> [initdb] CREATE DATABASE ${SPAR_DB}"
  psql -v ON_ERROR_STOP=1 -q --username "$POSTGRES_USER" --dbname postgres \
    -c "CREATE DATABASE \"${SPAR_DB}\" OWNER \"${POSTGRES_USER}\""
fi
run_sql_dir "$SPAR_DB" "${SQL_DIR}/spar"

# 3) yunhan-orderly：只建空库（表结构 + 种子由 orderly-api 启动迁移负责）
if ! psql -q --username "$POSTGRES_USER" --dbname postgres -tAc \
    "SELECT 1 FROM pg_database WHERE datname = '${ORDERLY_DB}'" | grep -q 1; then
  echo ">> [initdb] CREATE DATABASE ${ORDERLY_DB}（空库，待 orderly 启动迁移建表）"
  psql -v ON_ERROR_STOP=1 -q --username "$POSTGRES_USER" --dbname postgres \
    -c "CREATE DATABASE \"${ORDERLY_DB}\" OWNER \"${POSTGRES_USER}\""
fi

echo ">> [initdb] 完成：${ADMIN_DB} + ${SPAR_DB} + ${ORDERLY_DB}（空库）"
