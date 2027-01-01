#!/usr/bin/env bash
# ==============================================================================
#  导入 EMS 两个真实体验场景（养殖场 + 光储充）到服务器共享 PG / TDengine，
#  并把得到的 project_id 回填到服务器 .env，随后重启两个模拟器容器。
# ------------------------------------------------------------------------------
#  前提：ems-api / ems-web / tdengine 已部署且健康；服务器 .env 已填 EMS_* 变量；
#        Deploy yunhan-ems 已把 yunhan-ems 仓库的 deploy/demo 同步到 ${EMS_SRC_DIR}/deploy/demo。
#  做法：起一次性 python 容器，挂载 deploy/demo 目录，用 psycopg2 连共享 PG、
#        用 REST 连内网 tdengine:6041，调用 demo.py create --scenario。
#  可重复执行：同场景已存在会先删后建（project_id 会变），脚本随后回填 .env；
#             模拟器已部署时重启加载新 project_id，尚未部署时跳过重启（由 Deploy EMS Simulators 直接启动）。
#  用法（服务器 · deploy · /opt/yunhan-deploy，一般由 Actions「EMS 场景导入」触发）：
#     bash scripts/ems-seed.sh            # 导入两场景并回填 project_id
# ==============================================================================
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p state
exec 9> "state/.deploy.lock"
if ! flock -w 600 9; then
  echo "[ems-seed] 另一个部署/场景导入任务持有锁超过 600s，退出" >&2
  exit 1
fi
set -a; . ./.env; set +a

PYTHON_IMG="${IMAGE_REGISTRY:?IMAGE_REGISTRY 未设置}/python:3.13-slim"
EMS_SRC="${EMS_SRC_DIR:-/opt/yunhan-deploy/state/ems-src}"   # Deploy yunhan-ems 自动同步 deploy/demo 到该目录
[ -f "${EMS_SRC}/deploy/demo/demo.py" ] || {
  echo "[ems-seed] 缺少 ${EMS_SRC}/deploy/demo/demo.py：请先运行 Deploy yunhan-ems（会同步场景脚本），或自定义 EMS_SRC_DIR 指向 yunhan-ems 源码目录" >&2
  exit 1
}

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
  # 挂载点保持 deploy/demo 三层深度：demo.py 顶部用 Path(__file__).resolve().parents[2]
  # 定位仓库根（projects/yunhan-ems），只有 2 层的 /demo 会抛 IndexError。
  docker run --rm --network yunhan-net \
    -v "${EMS_SRC}/deploy/demo:/src/deploy/demo:ro" \
    -w /src/deploy/demo \
    -e "PG_URL=${PG_URL}" -e "TD_URL=${TD_URL}" \
    -e "TD_USER=${TD_USER}" -e "TD_PASS=${TD_PASS}" -e "TD_DB=${TD_DB}" \
    "${PYTHON_IMG}" sh -c '
      pip install --quiet --no-cache-dir -i https://mirrors.cloud.tencent.com/pypi/simple psycopg2-binary >/dev/null 2>&1 \
        || pip install --quiet --no-cache-dir psycopg2-binary >/dev/null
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

have_sim=0
for c in yunhan-farm-sim yunhan-pge-sim; do
  docker inspect "$c" >/dev/null 2>&1 && have_sim=1
done
if [ "$have_sim" = "1" ]; then
  SIM_TAG="$(cat state/yunhan-farm-sim.current 2>/dev/null || true)"
  [ -n "$SIM_TAG" ] || SIM_TAG="$(docker inspect -f '{{.Config.Image}}' yunhan-farm-sim 2>/dev/null | sed 's/.*://' || true)"
  [ -n "$SIM_TAG" ] || SIM_TAG="$(docker inspect -f '{{.Config.Image}}' yunhan-pge-sim 2>/dev/null | sed 's/.*://' || true)"
  if [ -n "$SIM_TAG" ]; then
    echo "[ems-seed] 重启两个模拟器容器以加载新 project_id（IMAGE_TAG=${SIM_TAG}）..."
    IMAGE_TAG="$SIM_TAG" docker compose up -d --force-recreate sim-farm sim-pge
  else
    echo "[ems-seed] !! 未识别现有模拟器镜像 tag，跳过重启；请重新运行 Deploy EMS Simulators 使新 project_id 生效" >&2
  fi
else
  echo "[ems-seed] 模拟器尚未部署，跳过重启（随后运行 Deploy EMS Simulators 会直接用新 project_id 启动）"
fi
echo "[ems-seed] 完成"
