#!/usr/bin/env bash
# ==============================================================================
#  幂等确保共享 PostgreSQL 中存在 yunhan_ems 库并导入 EMS 的 PG schema。
# ------------------------------------------------------------------------------
#  为什么需要这个脚本：
#    共享 PG 的 initdb/postgres/01-init-databases.sh 只在数据卷为空时跑一次，
#    服务器已上线，改 initdb 不会再执行。EMS 需要独立库 yunhan_ems（含 98 张表），
#    因此首次部署 EMS 时通过本脚本在现有 PG 实例上建库 + 导入 3 个 SQL。
#  幂等性：若 yunhan_ems 库已存在且含 ems_project 表，则直接跳过，绝不覆盖业务数据。
#  执行身份：deploy 用户（docker exec 到 yunhan-postgres 容器内以 postgres 超级用户执行）。
# ==============================================================================
set -euo pipefail

DB="${EMS_DB_NAME:-yunhan_ems}"
PG_CONTAINER="yunhan-postgres"
SQL_DIR="${EMS_SQL_DIR:-/opt/yunhan-deploy/initdb/postgres/sql/ems}"

echo "[ensure-ems-db] 检查库 ${DB} ..."
exists=$(docker exec -i "$PG_CONTAINER" psql -U "${POSTGRES_USER:-yunhan}" -d postgres -tAc \
  "SELECT 1 FROM pg_database WHERE datname='${DB}'" | tr -d '[:space:]')
if [ "$exists" != "1" ]; then
  echo "[ensure-ems-db] 创建空库 ${DB}"
  docker exec -i "$PG_CONTAINER" psql -U "${POSTGRES_USER:-yunhan}" -d postgres -v ON_ERROR_STOP=1 \
    -c "CREATE DATABASE \"${DB}\" OWNER \"${POSTGRES_USER:-yunhan}\""
fi

has_table=$(docker exec -i "$PG_CONTAINER" psql -U "${POSTGRES_USER:-yunhan}" -d "$DB" -tAc \
  "SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='ems_project'" \
  | tr -d '[:space:]')
if [ "$has_table" = "1" ]; then
  echo "[ensure-ems-db] ${DB} 已初始化（含 ems_project），跳过导入"
  exit 0
fi

for f in 01_yunhan_schema.sql 02_quartz.sql 03_yunhan_ems_schema.sql; do
  [ -f "${SQL_DIR}/${f}" ] || { echo "[ensure-ems-db] 缺少 SQL：${SQL_DIR}/${f}" >&2; exit 1; }
  echo "[ensure-ems-db] 导入 ${f} -> ${DB}"
  docker exec -i "$PG_CONTAINER" psql -U "${POSTGRES_USER:-yunhan}" -d "$DB" -v ON_ERROR_STOP=1 -q \
    < "${SQL_DIR}/${f}"
done

echo "[ensure-ems-db] 完成：${DB} 已就绪"
