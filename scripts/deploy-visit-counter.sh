#!/usr/bin/env bash
# ==============================================================================
#  部署 / 更新官网访问量计数服务 visit-counter
#  用法：bash scripts/deploy-visit-counter.sh <image-tag>      ← 以 deploy 用户运行，禁止 root
#  镜像由 .github/workflows/deploy-visit-counter.yml 构建推送，服务器只 pull
#
#  前提：先执行过 Deploy Global Config（已同步 docker-compose.yml / nginx / 本脚本）
#
#  流程：
#    1) 登录镜像仓库（.env 的 REGISTRY_USER / REGISTRY_TOKEN，同 deploy.sh）
#    2) pull yunhan-visit-counter:<tag>（单次超时 PULL_TIMEOUT，重试 2 次）
#    3) docker compose up -d visit-counter（VISIT_COUNTER_TAG 以环境变量传入）
#    4) 健康自检：http://127.0.0.1:${VISIT_COUNTER_PORT:-10083}/healthz（轮询 30s）
#       失败自动切回上一版本（state/visit-counter.current）
#    5) 记录 state/visit-counter.current / .previous / .history
# ==============================================================================
set -euo pipefail

TAG="${1:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0 ${TAG:-<tag>}" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "当前用户（$(id -un)）无权访问 Docker：需加入 docker 组（bootstrap.sh 已处理）" >&2
  exit 1
fi
if [ -z "$TAG" ]; then
  echo "用法：$0 <image-tag>" >&2
  exit 1
fi
if [ "$TAG" = "latest" ]; then
  echo "禁止使用 latest，请使用 commit SHA" >&2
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

# 注意：compose 文件所有服务都引用 ${IMAGE_TAG:?}，任何 docker compose 子命令都必须带 IMAGE_TAG；
# 本脚本只操作 visit-counter，这里给占位值满足插值（与 global-apply.sh 一致）
export IMAGE_TAG="${IMAGE_TAG:-check}"

mkdir -p state
# 与 deploy.sh / global-apply.sh 共用同一把锁，避免并发改 compose / 容器
exec 9> "state/.deploy.lock"
if ! flock -w 600 9; then
  echo "另一个部署任务已持有锁超过 600s，退出" >&2
  exit 1
fi

PORT="${VISIT_COUNTER_PORT:-10083}"
PREV="$(cat state/visit-counter.current 2>/dev/null || true)"
HISTORY="state/visit-counter.history"

echo "==> 部署 visit-counter  tag=${TAG}  registry=${IMAGE_REGISTRY}  端口=127.0.0.1:${PORT}  上一版本：${PREV:-（无）}"

# 镜像仓库凭据（TCR：填 .env 的 REGISTRY_USER / REGISTRY_TOKEN，自动 docker login）
if [ -n "${REGISTRY_USER:-}" ] && [ -n "${REGISTRY_TOKEN:-}" ]; then
  echo "==> [1/4] 登录镜像仓库 ${IMAGE_REGISTRY%%/*}"
  echo "$REGISTRY_TOKEN" | docker login "${IMAGE_REGISTRY%%/*}" -u "$REGISTRY_USER" --password-stdin
fi

echo "==> [2/4] 拉取镜像（单次超时 ${PULL_TIMEOUT:-300}s，最多尝试 2 次）"
PULL_QUIET=()
if docker compose pull --help 2>&1 | grep -q -- '--quiet'; then
  PULL_QUIET=(--quiet)
fi
pull_ok=0
for attempt in 1 2; do
  if command -v timeout >/dev/null 2>&1; then
    if VISIT_COUNTER_TAG="$TAG" timeout "${PULL_TIMEOUT:-300}" docker compose pull "${PULL_QUIET[@]}" visit-counter; then
      pull_ok=1
      break
    fi
  else
    if VISIT_COUNTER_TAG="$TAG" docker compose pull "${PULL_QUIET[@]}" visit-counter; then
      pull_ok=1
      break
    fi
  fi
  echo "!! 第 ${attempt}/2 次拉取镜像失败或超时" >&2
done
if [ "$pull_ok" -ne 1 ]; then
  echo "!! 拉取镜像失败（现网未变更）：请确认 yunhan-visit-counter 仓库已推 ${TAG}、REGISTRY_USER/REGISTRY_TOKEN 正确、服务器能访问 ${IMAGE_REGISTRY%%/*}" >&2
  echo "$(date -Iseconds 2>/dev/null || date) visit-counter ${TAG} failed reason=pull (no change)" >> "$HISTORY"
  exit 1
fi

rollback_to_prev() {
  echo "!! 部署失败，尝试回滚到 ${PREV}..." >&2
  VISIT_COUNTER_TAG="$TAG" docker compose logs --tail 30 visit-counter >&2 || true
  if [ -z "$PREV" ]; then
    echo "!! 无上一版本可回滚，停止本次启动的容器" >&2
    VISIT_COUNTER_TAG="$TAG" docker compose stop visit-counter >/dev/null 2>&1 || true
    echo "$(date -Iseconds 2>/dev/null || date) visit-counter ${TAG} failed (no prev)" >> "$HISTORY"
    return 1
  fi
  if VISIT_COUNTER_TAG="$PREV" docker compose up -d visit-counter >&2; then
    echo "==> 已回滚到 visit-counter ${PREV}" >&2
    echo "$(date -Iseconds 2>/dev/null || date) visit-counter ${TAG} failed rolled_back=${PREV}" >> "$HISTORY"
    return 0
  fi
  echo "!! 回滚失败，请人工介入" >&2
  echo "$(date -Iseconds 2>/dev/null || date) visit-counter ${TAG} failed rollback=failed(prev=${PREV})" >> "$HISTORY"
  return 1
}

echo "==> [3/4] 启动容器"
if ! VISIT_COUNTER_TAG="$TAG" docker compose up -d visit-counter; then
  rollback_to_prev || true
  exit 1
fi

echo "==> [4/4] 健康自检（http://127.0.0.1:${PORT}/healthz，最多 30s）"
healthy=0
for _ in $(seq 1 30); do
  if curl -fsS -o /dev/null --max-time 2 "http://127.0.0.1:${PORT}/healthz" 2>/dev/null; then
    healthy=1
    break
  fi
  sleep 1
done
if [ "$healthy" -ne 1 ]; then
  echo "!! 健康自检失败：http://127.0.0.1:${PORT}/healthz" >&2
  rollback_to_prev || true
  exit 1
fi
echo "    健康自检通过（健康检查已同时 PING Redis）"

[ -n "$PREV" ] && [ "$PREV" != "$TAG" ] && echo "$PREV" > state/visit-counter.previous
echo "$TAG" > state/visit-counter.current
echo "$(date -Iseconds 2>/dev/null || date) visit-counter ${TAG} ok" >> "$HISTORY"

echo "==> 部署完成：visit-counter ${TAG}"
