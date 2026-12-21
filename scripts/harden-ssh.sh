#!/usr/bin/env bash
# ==============================================================================
#  禁用 root SSH 登录与密码登录（一次性加固，root 运行）
# ------------------------------------------------------------------------------
#  前提（缺一不可，否则不要执行）：
#    1) deploy 的 authorized_keys 里已有可登录的公钥
#    2) 你已在另一个终端用 deploy 私钥成功登录过本机
#       （ssh -i <部署私钥> deploy@<服务器IP>）
#    3) GitHub Actions 以 deploy 用户部署至少成功过一次
#
#  执行时请保持当前 root 会话不要断开；执行后另开终端验证 deploy 仍可登录。
#  配置写到 /etc/ssh/sshd_config.d/00-yunhan-hardening.conf（00 前缀保证最先匹配生效，
#  覆盖云镜像自带的 50-cloud-init.conf）。
#
#  用法：sudo ./scripts/harden-ssh.sh
# ==============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 运行：sudo $0" >&2
  exit 1
fi

DEPLOY_USER="${DEPLOY_USER:-deploy}"
AUTH_KEYS="/home/${DEPLOY_USER}/.ssh/authorized_keys"

if [ ! -s "$AUTH_KEYS" ] || ! grep -qE '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-|sk-)' "$AUTH_KEYS"; then
  echo "!! ${AUTH_KEYS} 为空或没有有效公钥，拒绝禁用 root，以免把自己锁在服务器外" >&2
  echo "   请先写入部署公钥，例如：" >&2
  echo "   echo '<部署公钥>' | sudo tee -a ${AUTH_KEYS}" >&2
  exit 1
fi

if ! grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' /etc/ssh/sshd_config; then
  echo "!! /etc/ssh/sshd_config 未 Include /etc/ssh/sshd_config.d/*.conf，无法安全地下发加固配置" >&2
  echo "   请手工编辑 /etc/ssh/sshd_config：设置 PermitRootLogin no 与 PasswordAuthentication no" >&2
  exit 1
fi

chown -R "${DEPLOY_USER}:${DEPLOY_USER}" "/home/${DEPLOY_USER}/.ssh"
chmod 700 "/home/${DEPLOY_USER}/.ssh"
chmod 600 "$AUTH_KEYS"

OVERRIDE="/etc/ssh/sshd_config.d/00-yunhan-hardening.conf"
cat > "$OVERRIDE" <<'CONF'
# 由 yunhan-deploy/scripts/harden-ssh.sh 生成：
# 禁用 root 登录与密码登录，只允许 deploy 用密钥登录
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
CONF
chmod 644 "$OVERRIDE"

sshd -t
if systemctl list-unit-files | grep -q '^ssh\.service'; then
  systemctl reload ssh
else
  systemctl reload sshd
fi

cat <<EOF

==> 已禁用 root SSH 登录与密码登录（配置：${OVERRIDE}）

当前 root 会话请先不要关闭！立即另开一个终端验证：
  ssh -i <部署私钥> ${DEPLOY_USER}@<服务器IP> 'id && sudo -n /usr/sbin/nginx -t'

验证通过后再退出当前 root 会话。
若后续需要 root 维护，请走腾讯云控制台 VNC，而不是重新开放 root SSH。
EOF
