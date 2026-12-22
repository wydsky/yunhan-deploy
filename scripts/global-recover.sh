#!/usr/bin/env bash
# ==============================================================================
#  全局配置失败恢复（以 deploy 用户运行）
#  用法：bash scripts/global-recover.sh
# ------------------------------------------------------------------------------
#  把全局文件（nginx/ scripts/ initdb/ docker-compose.yml apps.conf）恢复到
#  Deploy Global workflow 在同步前生成的备份 state/global-prev，并校验 + reload nginx。
#
#  调用方：
#    - global-apply.sh 校验/自检失败时自动调用（带 GLOBAL_RECOVER_NO_LOCK=1，复用其持有的锁）
#    - Deploy Global workflow 的前序步骤（备份/同步）失败时的兜底步骤
#    - 也可由 deploy 用户人工执行
#  幂等：可重复执行；备份不存在时直接退出 0（无可恢复内容）。
#  注意：本脚本只恢复全局文件，不重启/回滚任何应用容器（容器版本由 state/<app>.current 决定）。
# ==============================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -eq 0 ]; then
  echo "禁止用 root 运行；请以部署用户（deploy）运行：$0" >&2
  exit 1
fi

if [ "${GLOBAL_RECOVER_NO_LOCK:-0}" != "1" ]; then
  mkdir -p state
  exec 9> "state/.deploy.lock"
  if ! flock -w 120 9; then
    echo "部署锁被占用（可能有部署仍在执行），无法执行全局恢复；请稍后人工确认" >&2
    exit 1
  fi
fi

BACKUP="${ROOT_DIR}/state/global-prev"
if [ ! -d "$BACKUP" ]; then
  echo "==> [global-recover] 未找到 state/global-prev 备份，跳过恢复"
  exit 0
fi

echo "==> [global-recover] 恢复部署前的全局文件：state/global-prev -> ${ROOT_DIR}/"

restore_item() {
  local name="$1"
  if [ ! -e "${BACKUP}/${name}" ]; then
    echo "    （备份中没有 ${name}，跳过）"
    return 0
  fi
  if [ -d "${BACKUP}/${name}" ]; then
    if command -v rsync >/dev/null 2>&1; then
      rsync -a --delete "${BACKUP}/${name}/" "${ROOT_DIR}/${name}/"
    else
      rm -rf "${ROOT_DIR:?}/${name}" && cp -a "${BACKUP}/${name}" "${ROOT_DIR}/${name}"
    fi
  else
    cp -a "${BACKUP}/${name}" "${ROOT_DIR}/${name}"
  fi
  echo "    已恢复 ${name}"
}

# scripts 放最后恢复（本脚本自身在 scripts/ 下；正在执行的进程持有旧文件句柄不受影响）
for item in nginx initdb docker-compose.yml apps.conf scripts; do
  restore_item "$item"
done

echo "==> 校验并重载宿主机 nginx"
if ! nginx_out="$(sudo -n /usr/sbin/nginx -t 2>&1)"; then
  echo "$nginx_out" >&2
  echo "!! 恢复备份后 nginx -t 仍失败，请人工检查 /etc/nginx 与 /opt/yunhan-deploy/nginx" >&2
  exit 1
fi
if ! sudo -n /usr/bin/systemctl reload nginx; then
  echo "!! 恢复备份后 nginx reload 失败，请人工检查 nginx 服务" >&2
  exit 1
fi

echo "==> [global-recover] 全局文件已恢复到部署前版本，nginx 已重载"
