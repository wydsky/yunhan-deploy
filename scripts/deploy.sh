#!/usr/bin/env bash
# ==============================================================================
#  部署 / 更新某个应用
#  用法：./scripts/deploy.sh <app> [image-tag]        ← 以 deploy 用户运行，禁止 root
#  例：  ssh deploy@<服务器> 'cd /opt/yunhan-deploy && bash scripts/deploy.sh yunhan-web 7dad1f8a1b2c'
#        （日常由 GitHub Actions 调用，不需要人登录服务器执行）
#  不传 tag 时使用 .env 中的 IMAGE_TAG
#
#  支持的应用（apps.conf）：yunhan-web / yunhan-admin / yunhan-spar / yunhan-orderly / 以后新注册的应用
#
#  权限模型（见 scripts/bootstrap.sh / scripts/install-ssl-helper.sh）：
#    - deploy 在 docker 组：可执行 docker compose pull / up / logs / login
#    - deploy 无通用 sudo；sudoers 白名单只放行：
#        /usr/sbin/nginx -t  /  /usr/bin/systemctl reload nginx
#        /usr/local/sbin/yunhan-setup-ssl（root 拥有的证书辅助脚本，只接受合法域名/--all）
#    - nginx 站点配置通过 /etc/nginx/conf.d 符号链接指向本仓库 nginx/；
#      本脚本在拉镜像前会检查证书与符号链接，缺失时自动调用辅助脚本签发 + 挂载
#      （首次部署无需再登录服务器手工跑 setup-ssl.sh）
#
#  流程（任何一步失败都会自动回滚容器）：
#    0) 检查域名证书与 nginx 站点挂载（缺失则自动签发/挂载，失败直接退出不改动容器）
#    1) pull 镜像（失败 = 现网未变更，直接退出）
#    2) compose up -d
#    3) 健康自检：直连 http://127.0.0.1:<port><health_path> 返回 2xx（轮询 60s）
#    4) nginx -t + reload，并做 HTTPS 可访问自检：
#         https://<domain><health_path>（--resolve 强制解析到 127.0.0.1，验证 TLS + 反代 + 后端全链路）
#    5) 全部通过才记录 state/<app>.current / previous / history
#  失败恢复（自动回滚容器）：
#    - 容器切回 state/<app>.current 记录的上一版本，并再次做健康 + HTTPS 自检
#    - 首次部署（无上一版本）：停止本次启动的容器，避免坏版本反复重启
#    - 回滚结果写入 state/<app>.history；回滚失败会明确提示人工介入
#  注意：nginx/compose/apps.conf/scripts 等全局文件由 Deploy Global workflow 同步，
#        本脚本不修改它们（部署失败不会回滚全局配置）。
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
# [前置] 确保域名证书与 nginx 站点符号链接存在（缺失时自动通过 root 辅助脚本签发/挂载）
#   - 已就绪（证书 + 符号链接都正确）：直接跳过，不调用 sudo
#   - 缺失且已安装 /usr/local/sbin/yunhan-setup-ssl：自动签发证书 + 建链接 + reload
#   - 缺失且未安装辅助脚本：给出一次性安装命令并退出（不改动现有容器）
# ------------------------------------------------------------------------------
if [ -f "nginx/conf.d/${APP}.conf" ]; then
  echo "==> 检查域名证书与 nginx 站点挂载（${DOMAIN}）"
  if [ -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ] && [ -L "/etc/nginx/conf.d/${APP}.conf" ] \
     && [ "$(readlink "/etc/nginx/conf.d/${APP}.conf" 2>/dev/null || true)" = "${ROOT_DIR}/nginx/conf.d/${APP}.conf" ]; then
    echo "    已就绪（证书 + 站点符号链接存在，跳过）"
  elif [ -x /usr/local/sbin/yunhan-setup-ssl ]; then
    echo "    证书或站点链接缺失，自动调用 root 辅助脚本签发/挂载：sudo -n /usr/local/sbin/yunhan-setup-ssl ${DOMAIN}"
    if ! sudo -n /usr/local/sbin/yunhan-setup-ssl "$DOMAIN"; then
      echo "!! 证书签发或 nginx 站点挂载失败：请检查 DNS ${DOMAIN} 是否已解析到本机、80 端口可达、.env 的 ACME_EMAIL 有效" >&2
      echo "$(now_ts) ${APP} ${TAG} failed reason=ssl" >> "$HISTORY"
      exit 1
    fi
  else
    echo "!! 域名 ${DOMAIN} 缺证书或 nginx 站点符号链接，且服务器未安装证书辅助脚本" >&2
    echo "   一次性安装（服务器 · root）：cd /opt/yunhan-deploy && bash scripts/install-ssl-helper.sh" >&2
    echo "   安装后重跑本次 Deploy 即自动签发（也可在 Actions 运行 Setup SSL workflow）" >&2
    echo "$(now_ts) ${APP} ${TAG} failed reason=ssl-helper-missing" >> "$HISTORY"
    exit 1
  fi
fi

# ------------------------------------------------------------------------------
# 自动回滚：容器切回上一版本 -> 再次健康 + HTTPS 自检
# 参数：<失败原因代码>（history 记录用）
# 返回：0 恢复成功；非 0 恢复失败或首次部署无上一版本（需人工介入）
# ------------------------------------------------------------------------------
rollback_to_prev() {
  local reason="$1"
  echo "" >&2
  echo "==> 部署失败（原因：${reason}），开始自动回滚容器..." >&2

  echo "    [1/3] 最近容器日志：" >&2
  # 注意：compose 文件所有服务都引用 ${IMAGE_TAG:?}，任何 docker compose 子命令都必须带 IMAGE_TAG
  IMAGE_TAG="$TAG" docker compose logs --tail 40 "${SERVICES[@]}" >&2 || true

  echo "    [2/3] 回滚容器" >&2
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

  echo "    [3/3] 校验回滚后的服务状态" >&2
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

# 镜像仓库凭据（TCR：填 .env 的 REGISTRY_USER / REGISTRY_TOKEN，自动 docker login）
if [ -n "${REGISTRY_USER:-}" ] && [ -n "${REGISTRY_TOKEN:-}" ]; then
  echo "==> [0/5] 登录镜像仓库 ${IMAGE_REGISTRY%%/*}"
  echo "$REGISTRY_TOKEN" | docker login "${IMAGE_REGISTRY%%/*}" -u "$REGISTRY_USER" --password-stdin
fi

echo "==> [1/5] 拉取镜像（单次超时 ${PULL_TIMEOUT:-300}s，最多尝试 ${PULL_RETRIES:-2} 次）"
# 说明：docker compose pull 在非 TTY（GitHub Actions 日志）里会把进度刷新逐行打印，
#       网络慢/卡住时会刷出成千上万行 "Downloading xMB"。这里用 --quiet 只输出结果，
#       并用 timeout 限制单次耗时；失败/超时会自动重试（已下载层会复用）。
PULL_QUIET=()
if docker compose pull --help 2>&1 | grep -q -- '--quiet'; then
  PULL_QUIET=(--quiet)
fi
PULL_TIMEOUT="${PULL_TIMEOUT:-300}"
PULL_RETRIES="${PULL_RETRIES:-2}"
pull_ok=0
for attempt in $(seq 1 "$PULL_RETRIES"); do
  if command -v timeout >/dev/null 2>&1; then
    if IMAGE_TAG="$TAG" timeout "$PULL_TIMEOUT" docker compose pull "${PULL_QUIET[@]}" "${SERVICES[@]}"; then
      pull_ok=1
      break
    fi
  else
    if IMAGE_TAG="$TAG" docker compose pull "${PULL_QUIET[@]}" "${SERVICES[@]}"; then
      pull_ok=1
      break
    fi
  fi
  echo "!! 第 ${attempt}/${PULL_RETRIES} 次拉取镜像失败或超时（单次上限 ${PULL_TIMEOUT}s）" >&2
done
if [ "$pull_ok" -ne 1 ]; then
  echo "!! 拉取镜像失败（现网未变更，无需回滚）：请检查镜像 tag 是否已推到仓库、.env 的 REGISTRY_USER/REGISTRY_TOKEN（TCR 用户名/密码）是否正确、服务器到 ${IMAGE_REGISTRY%%/*} 的网络是否可用" >&2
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
    echo "    !! 证书 /etc/letsencrypt/live/${DOMAIN} 不存在（前置步骤未完成），跳过 nginx 重载与 HTTPS 自检"
    echo "       请运行 Actions → Setup SSL，或在服务器 root 执行：./scripts/setup-ssl.sh ${DOMAIN}"
  elif [ ! -L "/etc/nginx/conf.d/${APP}.conf" ]; then
    echo "    !! /etc/nginx/conf.d/${APP}.conf 尚未指向本仓库配置（未建立符号链接），跳过 nginx 重载与 HTTPS 自检"
    echo "       请运行 Actions → Setup SSL，或在服务器 root 执行：./scripts/setup-ssl.sh ${DOMAIN}"
  else
    if ! nginx_out="$(sudo -n /usr/sbin/nginx -t 2>&1)"; then
      echo "$nginx_out" >&2
      echo "!! nginx -t 失败（nginx 配置属全局文件，由 Deploy Global workflow 校验与同步；若提示 sudo 需要密码，确认 /etc/sudoers.d/yunhan-deploy 已由 bootstrap.sh 写入）" >&2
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
