#!/usr/bin/env bash
# ==============================================================================
#  部署后自检（只读，不改任何文件/容器）
#  用法：bash scripts/selfcheck.sh <app> [expected-tag]
#
#  检查：
#    1) state/<app>.current 等于 expected-tag（防止「部署脚本半途失败但状态不一致」）
#    2) 每个 service 容器 running；有 healthcheck 的必须 healthy（最多等 60s）
#    3) 直连 http://127.0.0.1:<port><health_path> 返回 2xx
#    4) 经宿主机 nginx 的 https://<domain><health_path> 可访问（TLS 证书 + 反代 + 后端全链路）
#       （若站点尚未完成证书签发/nginx 挂载，跳过并提示：正常流程由 deploy.sh 自动完成）
#  任一失败返回非 0，由 GitHub Actions 据此触发自动回滚。
# ==============================================================================
set -euo pipefail

APP="${1:-}"
EXPECT_TAG="${2:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=scripts/lib.sh
. "${ROOT_DIR}/scripts/lib.sh"

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0 <app> [expected-tag]" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "当前用户（$(id -un)）无权访问 Docker" >&2
  exit 1
fi
if [ -z "$APP" ]; then
  echo "用法：$0 <app> [expected-tag]" >&2
  exit 1
fi
if [ ! -f .env ]; then
  echo "缺少 $ROOT_DIR/.env" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

if ! load_app_config; then
  exit 1
fi

FAIL=0
ok()  { echo "  [OK]   $*"; }
bad() { echo "  [FAIL] $*" >&2; FAIL=1; }

echo "==> 部署后自检：${APP}（${DOMAIN} -> 127.0.0.1:${PORT}${HEALTH_PATH}）"

# 1) 版本记录
CURRENT="$(cat "state/${APP}.current" 2>/dev/null || true)"
if [ -z "$CURRENT" ]; then
  bad "state/${APP}.current 不存在（尚无成功部署记录）"
elif [ -n "$EXPECT_TAG" ] && [ "$CURRENT" != "$EXPECT_TAG" ]; then
  bad "state/${APP}.current=${CURRENT}，期望 ${EXPECT_TAG}"
else
  ok "版本记录 state/${APP}.current=${CURRENT}"
fi
TAG_FOR_COMPOSE="${CURRENT:-${EXPECT_TAG:-unknown}}"

# 2) 容器 running / healthy（等待 healthcheck 转 healthy，最多 60s）
for svc in "${SERVICES[@]}"; do
  cid="$(IMAGE_TAG="$TAG_FOR_COMPOSE" docker compose ps -a -q "$svc" 2>/dev/null | head -n1 || true)"
  if [ -z "$cid" ]; then
    bad "service ${svc} 没有容器（未启动）"
    continue
  fi
  status=""
  health=""
  for i in $(seq 1 60); do
    status="$(docker inspect -f '{{.State.Status}}' "$cid" 2>/dev/null || echo unknown)"
    health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid" 2>/dev/null || echo unknown)"
    if [ "$status" = "running" ] && { [ "$health" = "healthy" ] || [ "$health" = "none" ]; }; then
      break
    fi
    if [ "$health" = "unhealthy" ]; then
      break
    fi
    sleep 1
  done
  cname="$(docker inspect -f '{{.Name}}' "$cid" 2>/dev/null | sed 's#^/##' || true)"
  if [ "$status" = "running" ] && { [ "$health" = "healthy" ] || [ "$health" = "none" ]; }; then
    ok "容器 ${cname:-$svc} 状态 running / health=${health}"
  else
    bad "容器 ${cname:-$svc} 状态 status=${status} / health=${health}"
  fi
done

# 3) 直连容器端口健康检查
HEALTH_TRIES=30
if wait_healthy "自检直连 ${TAG_FOR_COMPOSE}"; then
  ok "直连健康 http://127.0.0.1:${PORT}${HEALTH_PATH}"
else
  bad "直连健康检查失败 http://127.0.0.1:${PORT}${HEALTH_PATH}"
fi

# 4) 经宿主机 nginx 的 HTTPS 可访问性
if nginx_managed; then
  if check_via_nginx "自检 ${TAG_FOR_COMPOSE}"; then
    ok "HTTPS 可访问 https://${DOMAIN}${HEALTH_PATH}"
  else
    bad "HTTPS 不可访问 https://${DOMAIN}${HEALTH_PATH}（检查 nginx 配置 / 证书 / 反代端口）"
  fi
else
  echo "  [SKIP] nginx 站点尚未托管（缺 nginx/conf.d/${APP}.conf、证书 /etc/letsencrypt/live/${DOMAIN} 或 /etc/nginx/conf.d/${APP}.conf 符号链接；请运行 Actions → Setup SSL 或在服务器 root 执行 ./scripts/setup-ssl.sh ${DOMAIN}）"
fi

if [ "$FAIL" -ne 0 ]; then
  echo "!! 自检未通过：${APP}" >&2
  exit 1
fi
echo "==> 自检全部通过：${APP}"
