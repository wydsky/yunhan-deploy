#!/usr/bin/env bash
# ==============================================================================
#  部署 / 更新某个应用
#  用法：./scripts/deploy.sh <app> [image-tag]        ← 以 deploy 用户运行，禁止 root
#  例：  ssh deploy@<服务器> 'cd /opt/yunhan-deploy && bash scripts/deploy.sh yunhan-web 7dad1f8a1b2c'
#        （日常由 GitHub Actions 调用，不需要人登录服务器执行）
#  不传 tag 时使用 .env 中的 IMAGE_TAG
#
#  支持的应用：
#    yunhan-web    -> www.yunhanxx.com    容器 yunhan-web
#    yunhan-admin  -> admin.yunhanxx.com  容器 admin-api + admin-web（共享 postgres/redis）
#    yunhan-spar   -> spar.yunhanxx.com   容器 spar-api  + spar-web （共享 postgres/redis）
#
#  权限模型（见 scripts/bootstrap.sh）：
#    - deploy 在 docker 组：可执行 docker compose pull / up / logs / login
#    - deploy 无通用 sudo；sudoers 白名单只放行：
#        /usr/sbin/nginx -t  /  /usr/bin/systemctl reload nginx
#    - nginx 站点配置通过 /etc/nginx/conf.d 符号链接指向本仓库 nginx/，
#      由 scripts/setup-ssl.sh 首次建立；本脚本只做校验 + reload
#
#  流程：flock 串行 → docker compose pull → up -d → 健康检查 → nginx 重载 → 记录版本
#  健康检查失败时自动回滚到上一个版本
# ==============================================================================
set -euo pipefail

APP="${1:-}"
TAG="${2:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0 ${APP:-<app>} ${TAG:-}" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "当前用户（$(id -un)）无权访问 Docker：需加入 docker 组（bootstrap.sh 已处理），重新登录后生效" >&2
  exit 1
fi

mkdir -p state
# 多个 workflow 同时触发时串行执行，避免并发改 compose / nginx / state
exec 9> "state/.deploy.lock"
if ! flock -w 600 9; then
  echo "另一个部署任务已持有锁超过 600s，退出" >&2
  exit 1
fi

if [ ! -f .env ]; then
  echo "缺少 $ROOT_DIR/.env（以 deploy 身份 cp .env.example .env 并填写）" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

# 从 apps.conf（应用注册表）读取：services / domain / port_var / default_port / health_path
# 新增应用只需在 apps.conf 追加一行，无需修改本脚本
APPS_CONF="${ROOT_DIR}/apps.conf"
APP_SERVICES=""
APP_DOMAIN=""
APP_PORT_VAR=""
APP_PORT_DEFAULT=""
APP_HEALTH_PATH=""
if [ -f "$APPS_CONF" ]; then
  while IFS='|' read -r _app _services _domain _port_var _port_default _health; do
    case "$_app" in
      ''|'#'*) continue ;;
    esac
    if [ "$_app" = "$APP" ]; then
      APP_SERVICES="$_services"
      APP_DOMAIN="$_domain"
      APP_PORT_VAR="$_port_var"
      APP_PORT_DEFAULT="$_port_default"
      APP_HEALTH_PATH="$_health"
      break
    fi
  done < "$APPS_CONF"
fi
if [ -z "$APP_SERVICES" ] || [ -z "$APP_DOMAIN" ]; then
  echo "未知应用：${APP:-（空）}。可用应用（apps.conf）：" >&2
  sed -n 's/^\([a-z0-9][a-z0-9-]*\)|.*/  - \1/p' "$APPS_CONF" >&2 2>/dev/null || true
  exit 1
fi
read -r -a SERVICES <<< "$APP_SERVICES"
DOMAIN="$APP_DOMAIN"
if [ -n "$APP_PORT_VAR" ]; then
  PORT="${!APP_PORT_VAR:-$APP_PORT_DEFAULT}"
else
  PORT="$APP_PORT_DEFAULT"
fi
HEALTH_PATH="$APP_HEALTH_PATH"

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

echo "==> [4/5] 校验并重载宿主机 nginx（${DOMAIN}）"
if [ -f "nginx/conf.d/${APP}.conf" ]; then
  if [ ! -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]; then
    echo "    !! 证书 /etc/letsencrypt/live/${DOMAIN} 不存在，跳过 nginx 重载"
    echo "       首次上线请先在服务器由 root 执行一次：sudo ./scripts/setup-ssl.sh ${DOMAIN}"
  elif [ ! -L "/etc/nginx/conf.d/${APP}.conf" ]; then
    echo "    !! /etc/nginx/conf.d/${APP}.conf 尚未指向本仓库配置（未建立符号链接），跳过 nginx 重载"
    echo "       首次上线请先在服务器由 root 执行一次：sudo ./scripts/setup-ssl.sh ${DOMAIN}"
  else
    if ! nginx_out="$(sudo -n /usr/sbin/nginx -t 2>&1)"; then
      echo "$nginx_out" >&2
      echo "!! nginx -t 失败（若提示 sudo 需要密码，确认 /etc/sudoers.d/yunhan-deploy 已由 bootstrap.sh 写入）" >&2
      exit 1
    fi
    sudo -n /usr/bin/systemctl reload nginx
    echo "    nginx 配置已校验并重载（符号链接 -> ${ROOT_DIR}/nginx/conf.d/${APP}.conf）"
  fi
fi

echo "==> [5/5] 记录版本"
if [ -n "$PREV" ] && [ "$PREV" != "$TAG" ]; then
  echo "$PREV" > "state/${APP}.previous"
fi
echo "$TAG" > "state/${APP}.current"
echo "$(date -Iseconds 2>/dev/null || date) ${APP} ${TAG} ok" >> "state/${APP}.history"

echo "==> 部署完成：${APP} ${TAG}"
