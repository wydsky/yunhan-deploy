#!/usr/bin/env bash
# ==============================================================================
#  部署 / 更新某个应用
#  用法：sudo ./scripts/deploy.sh <app> [image-tag]
#  例：  sudo ./scripts/deploy.sh yunhan-web   7dad1f8a1b2c
#        sudo ./scripts/deploy.sh yunhan-admin ebac389ac2af
#        sudo ./scripts/deploy.sh yunhan-spar  b01c7fbe01ee
#  不传 tag 时使用 .env 中的 IMAGE_TAG
#
#  支持的应用：
#    yunhan-web    -> www.yunhanxx.com    容器 yunhan-web
#    yunhan-admin  -> admin.yunhanxx.com  容器 admin-api + admin-web（共享 postgres/redis）
#    yunhan-spar   -> spar.yunhanxx.com   容器 spar-api  + spar-web （共享 postgres/redis）
#
#  流程：flock 串行 → docker compose pull → up -d → 健康检查 → 安装 nginx 配置 → 记录版本
#  健康检查失败时自动回滚到上一个版本
# ==============================================================================
set -euo pipefail

APP="${1:-}"
TAG="${2:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 sudo 运行：sudo $0 ${APP:-<app>} ${TAG:-}" >&2
  exit 1
fi

# 多个 workflow 同时触发时串行执行，避免并发改 compose / nginx / state
exec 9>/var/lock/yunhan-deploy.lock
if ! flock -w 600 9; then
  echo "另一个部署任务已持有锁超过 600s，退出" >&2
  exit 1
fi

if [ ! -f .env ]; then
  echo "缺少 $ROOT_DIR/.env（先 cp .env.example .env 并填写）" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

# 应用 → 服务列表 / 域名 / 健康检查端点
case "${APP}" in
  yunhan-web)
    SERVICES=(yunhan-web)
    DOMAIN="www.yunhanxx.com"
    PORT="${WEB_PORT:-10080}"
    HEALTH_PATH="/"
    ;;
  yunhan-admin)
    SERVICES=(admin-api admin-web)
    DOMAIN="admin.yunhanxx.com"
    PORT="${ADMIN_WEB_PORT:-10081}"
    HEALTH_PATH="/api/health"
    ;;
  yunhan-spar)
    SERVICES=(spar-api spar-web)
    DOMAIN="spar.yunhanxx.com"
    PORT="${SPAR_WEB_PORT:-10082}"
    HEALTH_PATH="/api/health"
    ;;
  *)
    echo "未知应用：${APP:-（空）}。可用：yunhan-web / yunhan-admin / yunhan-spar" >&2
    exit 1
    ;;
esac

if [ -z "$TAG" ]; then
  TAG="${IMAGE_TAG:-}"
fi
if [ -z "$TAG" ]; then
  echo "缺少镜像 tag：用法 $0 $APP <tag>，或在 .env 设置 IMAGE_TAG" >&2
  exit 1
fi
if [ "$TAG" = "latest" ]; then
  echo "禁止使用 latest，请使用 commit SHA" >&2
  exit 1
fi

mkdir -p state

PREV=""
if [ -f "state/${APP}.current" ]; then
  PREV="$(cat "state/${APP}.current")"
fi

echo "==> 部署 ${APP}  tag=${TAG}  registry=${IMAGE_REGISTRY}"
echo "    服务：${SERVICES[*]}  域名：${DOMAIN}  端口：127.0.0.1:${PORT}"

# 私有仓库凭据（可选；GHCR 包设为 Public 后无需）
if [ -n "${REGISTRY_USER:-}" ] && [ -n "${REGISTRY_TOKEN:-}" ]; then
  echo "==> [0/5] 登录镜像仓库 ${IMAGE_REGISTRY%%/*}"
  echo "$REGISTRY_TOKEN" | docker login "${IMAGE_REGISTRY%%/*}" -u "$REGISTRY_USER" --password-stdin
fi

echo "==> [1/5] 拉取镜像"
# postgres/redis 等依赖不是本应用的 service，不会被 pull；它们由 compose up 按需拉起
IMAGE_TAG="$TAG" docker compose pull "${SERVICES[@]}"

echo "==> [2/5] 启动容器"
# 不带 --no-deps：首次部署时由 compose 先拉起共享 postgres/redis 并等健康检查通过
IMAGE_TAG="$TAG" docker compose up -d "${SERVICES[@]}"

echo "==> [3/5] 健康检查 http://127.0.0.1:${PORT}${HEALTH_PATH}"
healthy=0
for i in $(seq 1 60); do
  if curl -fsS -o /dev/null --max-time 3 "http://127.0.0.1:${PORT}${HEALTH_PATH}"; then
    healthy=1
    break
  fi
  sleep 1
done
if [ "$healthy" -ne 1 ]; then
  echo "!! 健康检查失败，最近日志：" >&2
  docker compose logs --tail 40 "${SERVICES[@]}" >&2 || true
  if [ -n "$PREV" ] && [ "$PREV" != "$TAG" ]; then
    echo "==> 自动回滚到上一个版本：${PREV}" >&2
    IMAGE_TAG="$PREV" docker compose up -d "${SERVICES[@]}" || true
  fi
  exit 1
fi

echo "==> [4/5] 安装 nginx 站点配置（${DOMAIN}）"
if [ -f "nginx/conf.d/${APP}.conf" ]; then
  if [ -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]; then
    install -m 644 nginx/conf.d/00-default.conf /etc/nginx/conf.d/00-default.conf
    mkdir -p /etc/nginx/snippets
    install -m 644 nginx/snippets/ssl-params.conf /etc/nginx/snippets/yunhan-ssl.conf
    install -m 644 "nginx/conf.d/${APP}.conf" "/etc/nginx/conf.d/${APP}.conf"
    nginx -t
    systemctl reload nginx
    echo "    nginx 配置已更新并重载"
  else
    echo "    !! 证书 /etc/letsencrypt/live/${DOMAIN} 不存在，跳过 nginx 站点配置"
    echo "       请先执行：sudo ./scripts/setup-ssl.sh ${DOMAIN}"
  fi
fi

echo "==> [5/5] 记录版本"
if [ -n "$PREV" ] && [ "$PREV" != "$TAG" ]; then
  echo "$PREV" > "state/${APP}.previous"
fi
echo "$TAG" > "state/${APP}.current"
echo "$(date -Iseconds 2>/dev/null || date) ${APP} ${TAG} ok" >> "state/${APP}.history"

echo "==> 部署完成：${APP} ${TAG}"
