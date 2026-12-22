#!/usr/bin/env bash
# ==============================================================================
#  部署 / 更新某个应用
#  用法：./scripts/deploy.sh <app> [image-tag]        ← 以 deploy 用户运行，禁止 root
#  例：  ssh deploy@<服务器> 'cd /opt/yunhan-deploy && bash scripts/deploy.sh yunhan-web 7dad1f8a1b2c'
#        （日常由 GitHub Actions 调用，不需要人登录服务器执行）
#  不传 tag 时使用 .env 中的 IMAGE_TAG
#
#  支持的应用（apps.conf）：yunhan-web / yunhan-admin / yunhan-spar / 以后新注册的应用
#
#  权限模型（见 scripts/bootstrap.sh）：
#    - deploy 在 docker 组：可执行 docker compose pull / up / logs / login
#    - deploy 无通用 sudo；sudoers 白名单只放行：
#        /usr/sbin/nginx -t  /  /usr/bin/systemctl reload nginx
#    - nginx 站点配置通过 /etc/nginx/conf.d 符号链接指向本仓库 nginx/，
#      由 scripts/setup-ssl.sh 首次建立；本脚本只做校验 + reload
#
#  流程（任何一步失败都会自动恢复到部署前状态）：
#    1) pull 镜像（失败 = 现网未变更，直接退出）
#    2) compose up -d
#    3) 健康自检：直连 http://127.0.0.1:<port><health_path> 返回 2xx（轮询 60s）
#    4) nginx -t + reload，并做 HTTPS 可访问自检：
#         https://<domain><health_path>（--resolve 强制解析到 127.0.0.1，验证 TLS + 反代 + 后端全链路）
#    5) 全部通过才记录 state/<app>.current / previous / history
#  失败恢复（自动回滚）：
#    - 恢复部署前 nginx 配置备份 state/nginx-prev（workflow 在 rsync 前生成）并 reload
#    - 容器切回 state/<app>.current 记录的上一版本，并再次做健康 + HTTPS 自检
#    - 首次部署（无上一版本）：停止本次启动的容器，避免坏版本反复重启
#    - 回滚结果写入 state/<app>.history；回滚失败会明确提示人工介入
# ==============================================================================
set -euo pipefail

APP="${1:-}"
TAG="${2:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=scripts/lib.sh
. "${ROOT_DIR}/scripts/lib.sh"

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

# 从 apps.conf 读取 services / domain / port_var / default_port / health_path
if ! load_app_config; then
  exit 1
fi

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
HISTORY="state/${APP}.history"

# ------------------------------------------------------------------------------
# 自动回滚：恢复 nginx 配置备份 -> 容器切回上一版本 -> 再次健康 + HTTPS 自检
# 参数：<失败原因代码>（history 记录用）
# 返回：0 恢复成功；非 0 恢复失败或首次部署无上一版本（需人工介入）
# ------------------------------------------------------------------------------
rollback_to_prev() {
  local reason="$1"
  echo "" >&2
  echo "==> 部署失败（原因：${reason}），开始自动恢复..." >&2

  echo "    [1/4] 最近容器日志：" >&2
  docker compose logs --tail 40 "${SERVICES[@]}" >&2 || true

  echo "    [2/4] 恢复部署前 nginx 配置" >&2
  if [ -d "state/nginx-prev" ]; then
    if ! restore_nginx_backup; then
      echo "    !! nginx 配置恢复未成功；运行中的 nginx 可能仍为旧配置，请人工检查 /etc/nginx" >&2
    fi
  else
    echo "    （无 state/nginx-prev 备份：nginx 配置文件保持现状；运行中的 nginx 未重新加载）" >&2
  fi

  echo "    [3/4] 回滚容器" >&2
  if [ -z "$PREV" ]; then
    echo "    !! 首次部署，无上一版本可回滚；停止本次启动的容器（${SERVICES[*]}）避免反复重启" >&2
    IMAGE_TAG="$TAG" docker compose stop "${SERVICES[@]}" >/dev/null 2>&1 || true
    echo "$(now_ts) ${APP} ${TAG} failed reason=${reason} rollback=none(last)" >> "$HISTORY"
    return 1
  fi

  if ! IMAGE_TAG="$PREV" docker compose up -d "${SERVICES[@]}" >&2; then
    echo "    !! 回滚失败：切回 ${PREV} 时 docker compose up -d 报错，请人工介入" >&2
    echo "$(now_ts) ${APP} ${TAG} failed reason=${reason} rollback=failed(prev=${PREV})" >> "$HISTORY"
    return 1
  fi
  if ! wait_healthy "回滚后 ${PREV}"; then
    echo "    !! 回滚后健康检查仍失败，请人工介入" >&2
    echo "$(now_ts) ${APP} ${TAG} failed reason=${reason} rollback=unhealthy(prev=${PREV})" >> "$HISTORY"
    return 1
  fi

  echo "    [4/4] 校验回滚后的服务状态" >&2
  if nginx_managed; then
    if check_via_nginx "回滚后 ${PREV}"; then
      echo "==> 自动回滚成功：${APP} 已恢复到 ${PREV}（容器健康 + HTTPS 可访问）" >&2
    else
      echo "!! 回滚后容器健康，但 HTTPS 自检仍失败，请检查 nginx 配置 / 证书" >&2
      echo "$(now_ts) ${APP} ${TAG} failed reason=${reason} rollback=https_unreachable(prev=${PREV})" >> "$HISTORY"
      return 1
    fi
  else
    echo "==> 自动回滚成功：${APP} 已恢复到 ${PREV}（容器健康；nginx 站点尚未托管，跳过 HTTPS 自检）" >&2
  fi
  echo "$(now_ts) ${APP} ${TAG} failed reason=${reason} rolled_back=${PREV}" >> "$HISTORY"
  return 0
}

echo "==> 部署 ${APP}  tag=${TAG}  registry=${IMAGE_REGISTRY}"
echo "    服务：${SERVICES[*]}  域名：${DOMAIN}  端口：127.0.0.1:${PORT}  上一版本：${PREV:-（无）}"

# 私有仓库凭据（可选；GHCR 包设为 Public 后无需）
if [ -n "${REGISTRY_USER:-}" ] && [ -n "${REGISTRY_TOKEN:-}" ]; then
  echo "==> [0/5] 登录镜像仓库 ${IMAGE_REGISTRY%%/*}"
  echo "$REGISTRY_TOKEN" | docker login "${IMAGE_REGISTRY%%/*}" -u "$REGISTRY_USER" --password-stdin
fi

echo "==> [1/5] 拉取镜像"
if ! IMAGE_TAG="$TAG" docker compose pull "${SERVICES[@]}"; then
  echo "!! 拉取镜像失败（现网未变更，无需回滚）：请检查镜像是否存在、GHCR 包是否 Public 或 REGISTRY 凭据" >&2
  echo "$(now_ts) ${APP} ${TAG} failed reason=pull (no change)" >> "$HISTORY"
  exit 1
fi

echo "==> [2/5] 启动容器"
if ! IMAGE_TAG="$TAG" docker compose up -d "${SERVICES[@]}"; then
  rollback_to_prev "compose-up" || true
  exit 1
fi

echo "==> [3/5] 健康自检（直连 http://127.0.0.1:${PORT}${HEALTH_PATH}）"
if ! wait_healthy "新版本 ${TAG}"; then
  rollback_to_prev "health" || true
  exit 1
fi
echo "    健康自检通过（直连 127.0.0.1:${PORT}）"

echo "==> [4/5] 校验并重载宿主机 nginx，并做 HTTPS 可访问自检（${DOMAIN}）"
if [ -f "nginx/conf.d/${APP}.conf" ]; then
  if [ ! -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]; then
    echo "    !! 证书 /etc/letsencrypt/live/${DOMAIN} 不存在，跳过 nginx 重载与 HTTPS 自检"
    echo "       首次上线请先在服务器由 root 执行一次：sudo ./scripts/setup-ssl.sh ${DOMAIN}"
  elif [ ! -L "/etc/nginx/conf.d/${APP}.conf" ]; then
    echo "    !! /etc/nginx/conf.d/${APP}.conf 尚未指向本仓库配置（未建立符号链接），跳过 nginx 重载与 HTTPS 自检"
    echo "       首次上线请先在服务器由 root 执行一次：sudo ./scripts/setup-ssl.sh ${DOMAIN}"
  else
    if ! nginx_out="$(sudo -n /usr/sbin/nginx -t 2>&1)"; then
      echo "$nginx_out" >&2
      echo "!! nginx -t 失败（若提示 sudo 需要密码，确认 /etc/sudoers.d/yunhan-deploy 已由 bootstrap.sh 写入）" >&2
      rollback_to_prev "nginx-test" || true
      exit 1
    fi
    if ! sudo -n /usr/bin/systemctl reload nginx; then
      echo "!! nginx reload 失败" >&2
      rollback_to_prev "nginx-reload" || true
      exit 1
    fi
    echo "    nginx 配置已校验并重载（符号链接 -> ${ROOT_DIR}/nginx/conf.d/${APP}.conf）"

    echo "==> [4b/5] HTTPS 可访问自检：https://${DOMAIN}${HEALTH_PATH}（--resolve -> 127.0.0.1）"
    if ! check_via_nginx "新版本 ${TAG}"; then
      rollback_to_prev "https-check" || true
      exit 1
    fi
    echo "    HTTPS 可访问自检通过"
  fi
fi

echo "==> [5/5] 记录版本"
if [ -n "$PREV" ] && [ "$PREV" != "$TAG" ]; then
  echo "$PREV" > "state/${APP}.previous"
fi
echo "$TAG" > "state/${APP}.current"
echo "$(now_ts) ${APP} ${TAG} ok" >> "$HISTORY"

echo "==> 部署完成：${APP} ${TAG}（健康自检 + 可访问自检通过）"
