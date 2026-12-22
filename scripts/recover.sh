#!/usr/bin/env bash
# ==============================================================================
#  部署失败兜底恢复：确保服务器回到 state/<app>.current 记录的上一成功版本
#  （GitHub Actions 的 deploy job 在部署步骤失败时自动调用；也可人工以 deploy 运行）
#  用法：bash scripts/recover.sh <app>
#
#  做三件事（幂等，可重复执行）：
#    1) 以 state/<app>.current 记录的版本重新拉起容器（首次部署失败则停止本次容器）
#    2) 若存在部署前备份 state/nginx-prev，恢复 nginx 配置并校验 + reload
#    3) 健康自检 + 经宿主机 nginx 的 HTTPS 可访问自检
#  注意：deploy.sh 自身失败时已做一轮回滚；本脚本是 workflow 层兜底（如 ssh 中断、脚本异常）。
# ==============================================================================
set -euo pipefail

APP="${1:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=scripts/lib.sh
. "${ROOT_DIR}/scripts/lib.sh"

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0 <app>" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "当前用户（$(id -un)）无权访问 Docker" >&2
  exit 1
fi
if [ -z "$APP" ]; then
  echo "用法：$0 <app>" >&2
  exit 1
fi
if ! printf '%s' "$APP" | grep -qE '^[a-z0-9][a-z0-9-]*$'; then
  echo "非法应用名：${APP}（只能用小写字母、数字、连字符）" >&2
  exit 1
fi
if [ ! -f .env ]; then
  echo "缺少 $ROOT_DIR/.env，无法恢复" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

if ! load_app_config; then
  exit 1
fi

mkdir -p state
exec 9> "state/.deploy.lock"
if ! flock -w 120 9; then
  echo "部署锁被占用（可能有部署仍在执行），跳过兜底恢复；请稍后人工确认" >&2
  exit 1
fi

CURRENT="$(cat "state/${APP}.current" 2>/dev/null || true)"
HISTORY="state/${APP}.history"

echo "==> [recover] 兜底恢复 ${APP}：上次成功版本 = ${CURRENT:-（无记录，首次部署尚未成功）}"

# 1) 容器确保为上次成功版本
if [ -n "$CURRENT" ]; then
  if ! IMAGE_TAG="$CURRENT" docker compose up -d "${SERVICES[@]}"; then
    echo "!! 兜底恢复失败：无法以 ${CURRENT} 启动容器，请人工介入" >&2
    echo "$(now_ts) ${APP} recover=failed reason=compose-up current=${CURRENT}" >> "$HISTORY"
    exit 1
  fi
  if ! wait_healthy "兜底恢复 ${CURRENT}"; then
    echo "!! 兜底恢复失败：${CURRENT} 容器健康检查未通过，请人工介入" >&2
    docker compose logs --tail 40 "${SERVICES[@]}" >&2 || true
    echo "$(now_ts) ${APP} recover=failed reason=unhealthy current=${CURRENT}" >> "$HISTORY"
    exit 1
  fi
else
  echo "    （首次部署失败，无上一版本：停止本次启动的服务容器 ${SERVICES[*]}）"
  IMAGE_TAG="${IMAGE_TAG:-unknown}" docker compose stop "${SERVICES[@]}" >/dev/null 2>&1 || true
fi

# 2) 恢复部署前的 nginx 配置备份
if [ -d "state/nginx-prev" ]; then
  if ! restore_nginx_backup; then
    echo "!! 恢复 nginx 配置备份失败，请人工检查 /etc/nginx 与 /opt/yunhan-deploy/nginx" >&2
  fi
fi

# 3) 经 nginx 的 HTTPS 可访问自检
if [ -n "$CURRENT" ]; then
  if nginx_managed; then
    if ! check_via_nginx "兜底恢复 ${CURRENT}"; then
      echo "!! 兜底恢复后容器健康，但 HTTPS 自检仍失败，请人工检查 nginx / 证书 / 防火墙" >&2
      echo "$(now_ts) ${APP} recover=failed reason=https current=${CURRENT}" >> "$HISTORY"
      exit 1
    fi
    echo "==> 兜底恢复成功：${APP} 已回到 ${CURRENT}（容器健康 + HTTPS 可访问）"
  else
    echo "==> 兜底恢复完成：${APP} 已回到 ${CURRENT}（容器健康；nginx 站点尚未托管，跳过 HTTPS 自检）"
  fi
else
  echo "==> 兜底恢复完成：首次部署失败，相关容器已停止"
fi
echo "$(now_ts) ${APP} recover=ok current=${CURRENT:-none}" >> "$HISTORY"
