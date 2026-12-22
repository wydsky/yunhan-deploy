#!/usr/bin/env bash
# ==============================================================================
#  全局配置应用与自检（以 deploy 用户运行；由 Deploy Global workflow 调用）
#  用法：bash scripts/global-apply.sh
# ------------------------------------------------------------------------------
#  全局文件 = nginx/（全部站点与公共 snippets）、scripts/、docker-compose.yml、
#             apps.conf、initdb/、.env.example —— 由 Deploy Global workflow 单独同步，
#             不随任何单个应用的 Deploy workflow 下发。
#
#  本脚本在全局文件同步之后执行：
#    1) 校验 docker-compose.yml 语法（带 .env 变量）
#    2) 校验并重载宿主机 nginx（nginx -t + systemctl reload nginx）
#    3) 全局自检：对 apps.conf 里已部署过的应用（存在 state/<app>.current）逐个执行 selfcheck.sh
#  任一步失败：调用 scripts/global-recover.sh 把全局文件恢复到 state/global-prev 备份并 reload nginx，
#              然后以非零退出（workflow 变红）。
#  与 scripts/deploy.sh 共用同一把锁 state/.deploy.lock：全局更新与应用部署串行，避免互相干扰。
# ==============================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=scripts/lib.sh
. "${ROOT_DIR}/scripts/lib.sh"

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0" >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "当前用户（$(id -un)）无权访问 Docker：需加入 docker 组（bootstrap.sh 已处理），重新登录后生效" >&2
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

mkdir -p state
# 与 deploy.sh 共用同一把锁：全局更新与任意应用部署互斥
exec 9> "state/.deploy.lock"
if ! flock -w 600 9; then
  echo "另一个部署/全局更新任务已持有锁超过 600s，退出" >&2
  exit 1
fi

# 失败时自动恢复全局文件并退出
recover_and_exit() {
  local reason="$1"
  echo "" >&2
  echo "!! 全局配置应用失败：${reason}" >&2
  if [ -d "state/global-prev" ]; then
    echo "==> 自动恢复部署前的全局文件（state/global-prev）..." >&2
    if ! GLOBAL_RECOVER_NO_LOCK=1 bash "${ROOT_DIR}/scripts/global-recover.sh"; then
      echo "!! 全局自动恢复失败，请人工介入" >&2
    fi
  else
    echo "!! 未找到 state/global-prev 备份，无法自动恢复，请人工介入" >&2
  fi
  exit 1
}

echo "==> [1/3] 校验 docker-compose.yml 语法（使用服务器 .env）"
if ! IMAGE_TAG="${IMAGE_TAG:-check}" docker compose config --quiet; then
  recover_and_exit "docker-compose.yml 校验失败（语法错误或 .env 缺少必填变量）"
fi
echo "    docker-compose.yml 校验通过"

echo "==> [2/3] 校验并重载宿主机 nginx"
if ! nginx_out="$(sudo -n /usr/sbin/nginx -t 2>&1)"; then
  echo "$nginx_out" >&2
  recover_and_exit "nginx -t 失败"
fi
if ! sudo -n /usr/bin/systemctl reload nginx; then
  recover_and_exit "nginx reload 失败"
fi
echo "    nginx -t 通过并已 reload"

echo "==> [3/3] 全局自检（apps.conf 中已部署过的应用逐个复核）"
failed_apps=""
checked=0
while IFS='|' read -r app _rest; do
  case "$app" in
    ''|'#'*) continue ;;
  esac
  if [ ! -f "state/${app}.current" ]; then
    echo "  [SKIP] ${app}（尚未部署过，跳过自检）"
    continue
  fi
  if bash "${ROOT_DIR}/scripts/selfcheck.sh" "$app" </dev/null; then
    checked=$((checked + 1))
  else
    failed_apps="${failed_apps} ${app}"
  fi
done < "${ROOT_DIR}/apps.conf"

if [ -n "$failed_apps" ]; then
  recover_and_exit "全局自检未通过：${failed_apps# }"
fi

echo "==> 全局配置应用完成：nginx 已重载，已部署应用自检通过（${checked} 个）"
