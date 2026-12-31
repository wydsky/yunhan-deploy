#!/usr/bin/env sh
# 把 compose 注入的环境变量拼成 `ems-sim web` 参数（纯 ASCII，避免容器编码问题）。
set -eu

set -- web \
  --bind "${SIM_BIND:-0.0.0.0:80}" \
  --web-user "${SIM_WEB_USER:-admin}" \
  --web-password "${SIM_WEB_PASSWORD:-admin123}" \
  --scenario "${SIM_SCENARIO:?SIM_SCENARIO 未设置}" \
  --templates "${SIM_TEMPLATES:-templates/devices}" \
  --scenarios "${SIM_SCENARIOS:-templates/scenarios}" \
  --gateway-device-id "${SIM_GATEWAY_ID:?SIM_GATEWAY_ID 未设置}"

if [ -n "${SIM_EMS:-}" ]; then
  set -- "$@" --ems "$SIM_EMS"
fi
if [ -n "${SIM_USERNAME:-}" ]; then
  set -- "$@" --username "$SIM_USERNAME"
fi
if [ -n "${SIM_PASSWORD:-}" ]; then
  set -- "$@" --password "$SIM_PASSWORD"
fi
if [ -n "${SIM_TENANT_ID:-}" ]; then
  set -- "$@" --tenant-id "$SIM_TENANT_ID"
fi
if [ -n "${SIM_PROJECT_ID:-}" ]; then
  set -- "$@" --project-id "$SIM_PROJECT_ID"
fi
if [ -n "${SIM_EXTRA:-}" ]; then
  # SIM_EXTRA 为固定受控参数（如 "--auto-connect --speed 1 --watch-sse"）
  set -- "$@" ${SIM_EXTRA}
fi

echo "[entrypoint] exec ems-sim $*"
exec /app/ems-sim "$@"
