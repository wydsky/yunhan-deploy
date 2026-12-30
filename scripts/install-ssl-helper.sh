#!/usr/bin/env bash
# ==============================================================================
#  安装/更新「证书自动签发」root 辅助脚本与 sudoers 白名单（一次性，仅 root）
# ------------------------------------------------------------------------------
#  背景：Deploy/Setup SSL 等 GitHub Actions 以非 root 的 deploy 用户登录服务器，
#        而签发 Let's Encrypt 证书、写 /etc/nginx 符号链接需要 root。本脚本把
#        scripts/setup-ssl.sh 安装为 root 拥有的 /usr/local/sbin/yunhan-setup-ssl，
#        并在 /etc/sudoers.d/yunhan-deploy 中只对这一条命令放行 NOPASSWD（不接受任意命令）。
#  时机：
#    - 新服务器：由 scripts/bootstrap.sh 自动调用，无需单独执行
#    - 已有服务器：升级本仓库后，以 root 执行一次即可
#        cd /opt/yunhan-deploy && bash scripts/install-ssl-helper.sh
#    - 以后若 scripts/setup-ssl.sh 有更新，也需要 root 重跑一次本脚本同步安装副本
#  幂等：可反复执行。
# ==============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "需要 root 权限：sudo bash $0" >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${ROOT_DIR}/scripts/setup-ssl.sh"
HELPER="/usr/local/sbin/yunhan-setup-ssl"
DEPLOY_USER="${DEPLOY_USER:-deploy}"
SUDOERS_FILE="/etc/sudoers.d/yunhan-deploy"

[ -f "$SRC" ] || { echo "缺少 ${SRC}（请在 yunhan-deploy 仓库目录内执行本脚本）" >&2; exit 1; }
id -u "$DEPLOY_USER" >/dev/null 2>&1 || { echo "找不到部署用户：${DEPLOY_USER}" >&2; exit 1; }

NGINX_BIN="${NGINX_BIN:-$(command -v nginx || true)}"
NGINX_BIN="${NGINX_BIN:-/usr/sbin/nginx}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-$(command -v systemctl || true)}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-/usr/bin/systemctl}"
[ -x "$NGINX_BIN" ] || { echo "找不到 nginx：${NGINX_BIN}" >&2; exit 1; }
[ -x "$SYSTEMCTL_BIN" ] || { echo "找不到 systemctl：${SYSTEMCTL_BIN}" >&2; exit 1; }

echo "[1/2] 安装 root 辅助脚本：${HELPER}（root:root 0755，独立于 deploy 可写目录）"
install -d -m 755 /usr/local/sbin
install -o root -g root -m 0755 "$SRC" "$HELPER"

echo "[2/2] 更新 sudoers 白名单：${SUDOERS_FILE}"
TMP="${SUDOERS_FILE}.tmp"
cat > "$TMP" <<SUDOERS
# 由 yunhan-deploy 维护（scripts/bootstrap.sh / scripts/install-ssl-helper.sh 生成，请勿手工修改）
# 1) nginx 配置校验与重载（scripts/deploy.sh / global-apply.sh 用到）
# 2) 证书签发 + nginx 站点挂载 helper（脚本内部只接受 apps.conf 中已注册的合法域名或 --all）
${DEPLOY_USER} ALL=(root) NOPASSWD: ${NGINX_BIN} -t, ${SYSTEMCTL_BIN} reload nginx
${DEPLOY_USER} ALL=(root) NOPASSWD: ${HELPER} "", ${HELPER} *
SUDOERS
chmod 440 "$TMP"
if ! visudo -cf "$TMP" >/dev/null; then
  rm -f "$TMP"
  echo "!! sudoers 语法校验失败，未做任何更改" >&2
  exit 1
fi
mv "$TMP" "$SUDOERS_FILE"
chown root:root "$SUDOERS_FILE"
chmod 440 "$SUDOERS_FILE"

echo "==> 完成"
echo "    - 辅助脚本：${HELPER}（root:root 755）"
echo "    - sudoers：${SUDOERS_FILE}（deploy 仅可免密执行 nginx -t / systemctl reload nginx / yunhan-setup-ssl）"
echo "    - 之后 Actions 的 Setup SSL 或任意应用 Deploy 会自动签发证书并挂载 nginx，无需再手工执行"
