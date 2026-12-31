#!/usr/bin/env bash
# ==============================================================================
#  导入 EMS 两个真实体验场景（养殖场 + 光储充）到服务器共享 PG / TDengine，
#  并把得到的 project_id 回填到服务器 .env，随后重启两个模拟器容器。
# ------------------------------------------------------------------------------
#  前提：ems-api / ems-web / tdengine 已部署且健康；服务器 .env 已填 EMS_* 变量。
#  做法：起一次性 python 容器，挂载 deploy/demo 目录，用 psycopg2 连共享 PG、
#        用 REST 连内网 tdengine:6041，调用 demo.py create --scenario。
#  幂等：demo.py 按 project_code 判重，重复执行会跳过已存在的项目。
#  用法（服务器 · deploy · /opt/yunhan-deploy）：
#     bash scripts/ems-seed.sh            # 导入两场景并回填 project_id
# ==============================================================================
set -euo pipefail

cd "$(dirname "$0")/.."
set -a; . ./.env; set +a

PYTHON_IMG="${IMAGE_REGISTRY:?IMAGE_REGISTRY 未设置}/python:3.13-slim"
EMS_SRC="${EMS_SRC_DIR:-/opt/yunhan-ems-src}"   # yunhan-ems 源码（含 deploy/demo/）

PG_USER="${POSTGRES_USER:-yunhan}"
PG_PASS="${POSTGRES_PASSWORD:?POSTGRES_PASSWORD 未设置}"
PG_DB="${EMS_DB_NAME:-yunhan_ems}"
TD_USER="${EMS_TSDB_USERNAME:-yunhan_ems}"
TD_PASS="${EMS_TSDB_PASSWORD:-Yunhan_ems_2026}"
TD_DB="${EMS_TSDB_DATABASE:-yunhan_ems}"
SEED_USER="${EMS_SEED_USER:-admin}"
SEED_PASS="${EMS_SEED_PASSWORD:-admin123}"

PG_URL="postgres://${PG_USER}:${PG_PASS}@postgres:5432/${PG_DB}"
TD_URL="http://tdengine:6041"

# demo.py 的 create 重算步骤会以 admin/admin123 登录后端调 /ems/energy/recalc，
# 因此演示环境需保持 ENFORCE_INITIAL_PASSWORD_CHANGE=false 且 admin 初始口令为 admin123。
run_demo() {
  docker run --rm --network yunhan-net \
    -v "${EMS_SRC}/deploy/demo:/demo:ro" \
    -w /demo \
    -e "PG_URL=${PG_URL}" -e "TD_URL=${TD_URL}" \
    -e "TD_USER=${TD_USER}" -e "TD_PASS=${TD_PASS}" -e "TD_DB=${TD_DB}" \
    "${PYTHON_IMG}" sh -c '
      pip install --quiet --no-cache-dir psycopg2-binary >/dev/null
      python3 demo.py create --scenario farm-energy \
        --mysql-url "$PG_URL" --td-url "$TD_URL" --td-user "$TD_USER" \
        --td-pass "$TD_PASS" --td-db "$TD_DB" --backend http://ems-api:8090
      python3 demo.py create --scenario pv-ess-ev-park \
        --mysql-url "$PG_URL" --td-url "$TD_URL" --td-user "$TD_USER" \
        --td-pass "$TD_PASS" --td-db "$TD_DB" --backend http://ems-api:8090
    '
}

echo "[ems-seed] 导入养殖场 + 光储充场景 ..."
run_demo

echo "[ems-seed] 读取 project_id ..."
get_pid() {
  docker exec -i yunhan-postgres psql -U "$PG_USER" -d "$PG_DB" -tAc \
    "select project_id from ems_project where project_code='$1' and del_flag<>'2' order by project_id desc limit 1" \
    | tr -d '[:space:]'
}
FARM_PID="$(get_pid 'DEMO-FARM')"
PGE_PID="$(get_pid 'DEMO-PV-ESS-EV')"
[ -n "$FARM_PID" ] && [ -n "$PGE_PID" ] || { echo "[ems-seed] 未能读取 project_id" >&2; exit 1; }
echo "[ems-seed] DEMO-FARM=$FARM_PID  DEMO-PV-ESS-EV=$PGE_PID"

set_env() {
  local key="$1" val="$2"
  if grep -q "^${key}=" .env; then
    sed -i "s|^${key}=.*|${key}=${val}|" .env
  else
    echo "${key}=${val}" >> .env
  fi
}
set_env EMS_FARM_PROJECT_ID "$FARM_PID"
set_env EMS_PGE_PROJECT_ID "$PGE_PID"

echo "[ems-seed] 重启两个模拟器容器以加载新 project_id ..."
IMAGE_TAG="${IMAGE_TAG:-${EMS_SEED_TAG:-seed}}" docker compose up -d sim-farm sim-pge
echo "[ems-seed] 完成"
