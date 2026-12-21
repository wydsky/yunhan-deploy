#!/usr/bin/env bash
# ==============================================================================
#  云瀚服务器一次性初始化（Ubuntu 22.04 / 24.04）——仅首次由 root 执行
# ------------------------------------------------------------------------------
#  做这几件事：
#    1) 安装 docker（含 compose 插件）/ nginx / certbot / rsync / ufw
#    2) 创建部署用户 deploy（密码锁定，只能 SSH 密钥登录），加入 docker 组
#    3) 写入 deploy 的 SSH 公钥（DEPLOY_PUBKEY / DEPLOY_PUBKEY_FILE）
#    4) /opt/yunhan-deploy 归 deploy 所有；/var/backups/yunhan 归 deploy 所有
#    5) 写入 /etc/sudoers.d/yunhan-deploy：只允许 deploy 免密执行
#         nginx -t  /  systemctl reload nginx
#    6) UFW 放行 22/80/443、2G swap、certbot 续期 reload 钩子
#
#  用法（先 clone 本仓库到 /opt/yunhan-deploy，以 root 在 /opt/yunhan-deploy 下执行）：
#    cd /opt/yunhan-deploy
#    DEPLOY_PUBKEY='<部署公钥整行>' bash ./scripts/bootstrap.sh
#    （不传公钥也行，之后按 README 手动写入 deploy 的 authorized_keys；
#      详细步骤见 docs/首次上线操作手册.md）
#
#  ⚠️ 本脚本只用于首次初始化。之后所有变更（代码、配置、镜像）一律走
#     GitHub Actions；服务器上唯一允许的手工改动是 /opt/yunhan-deploy/.env。
# ==============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "首次初始化需要 root：sudo DEPLOY_PUBKEY='...' bash $0" >&2
  exit 1
fi

DEPLOY_USER="${DEPLOY_USER:-deploy}"
DEPLOY_HOME="/home/${DEPLOY_USER}"
DEPLOY_ROOT="/opt/yunhan-deploy"
BACKUP_DIR="/var/backups/yunhan"
NGINX_BIN="/usr/sbin/nginx"
SYSTEMCTL_BIN="/usr/bin/systemctl"

if [ ! -f "${DEPLOY_ROOT}/scripts/deploy.sh" ]; then
  echo "!! ${DEPLOY_ROOT} 里没有本仓库（缺 scripts/deploy.sh）" >&2
  echo "   请先 clone 再运行本脚本：" >&2
  echo "   git clone https://github.com/wydsky/yunhan-deploy.git ${DEPLOY_ROOT}" >&2
  echo "   cd ${DEPLOY_ROOT} && DEPLOY_PUBKEY='<部署公钥整行>' bash ./scripts/bootstrap.sh" >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

echo "[1/8] 安装基础软件（nginx / certbot / rsync / ufw）..."
apt-get update -y
apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg rsync nginx certbot ufw

echo "[2/8] 安装 Docker（含 compose 插件）..."
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
  sh /tmp/get-docker.sh --mirror Aliyun
  rm -f /tmp/get-docker.sh
fi
systemctl enable --now docker
docker --version
docker compose version

echo "[3/8] 创建部署用户 ${DEPLOY_USER}（密码锁定，仅 SSH 密钥登录）..."
if ! id -u "$DEPLOY_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "$DEPLOY_USER"
fi
# useradd 默认密码为锁定状态，再显式锁一次，防止后续被设置密码
passwd -l "$DEPLOY_USER" >/dev/null 2>&1 || true
# docker 组：让 deploy 无需 sudo 即可执行 docker compose（部署必需）
usermod -aG docker "$DEPLOY_USER"
id "$DEPLOY_USER"

echo "[4/8] 配置 ${DEPLOY_USER} 的 SSH 公钥与目录权限..."
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "${DEPLOY_HOME}/.ssh"
touch "${DEPLOY_HOME}/.ssh/authorized_keys"
chown "${DEPLOY_USER}:${DEPLOY_USER}" "${DEPLOY_HOME}/.ssh/authorized_keys"
chmod 600 "${DEPLOY_HOME}/.ssh/authorized_keys"

PUBKEY="${DEPLOY_PUBKEY:-}"
if [ -z "$PUBKEY" ] && [ -n "${DEPLOY_PUBKEY_FILE:-}" ] && [ -f "${DEPLOY_PUBKEY_FILE}" ]; then
  PUBKEY="$(cat "${DEPLOY_PUBKEY_FILE}")"
fi
if [ -n "$PUBKEY" ]; then
  if grep -qxF "$PUBKEY" "${DEPLOY_HOME}/.ssh/authorized_keys"; then
    echo "  公钥已存在，跳过"
  else
    printf '%s\n' "$PUBKEY" >> "${DEPLOY_HOME}/.ssh/authorized_keys"
    echo "  公钥已写入 ${DEPLOY_HOME}/.ssh/authorized_keys"
  fi
else
  echo "  !! 未提供 DEPLOY_PUBKEY，稍后请手动写入："
  echo "     echo '<部署公钥>' | sudo tee -a ${DEPLOY_HOME}/.ssh/authorized_keys"
fi

# 部署目录归 deploy 所有：GHA 以 deploy 身份 rsync 写入，deploy.sh 也以 deploy 运行
mkdir -p "$DEPLOY_ROOT"
chown -R "${DEPLOY_USER}:${DEPLOY_USER}" "$DEPLOY_ROOT"
chmod 755 "$DEPLOY_ROOT"
if [ -f "${DEPLOY_ROOT}/.env" ]; then
  chown "${DEPLOY_USER}:${DEPLOY_USER}" "${DEPLOY_ROOT}/.env"
  chmod 600 "${DEPLOY_ROOT}/.env"
fi
# 备份目录也归 deploy：日常备份以 deploy 身份执行（docker 在 docker 组）
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$BACKUP_DIR"

echo "[5/8] 写入 sudoers 白名单（仅 nginx 校验与重载）..."
[ -x "$NGINX_BIN" ] || { echo "找不到 ${NGINX_BIN}" >&2; exit 1; }
[ -x "$SYSTEMCTL_BIN" ] || { echo "找不到 ${SYSTEMCTL_BIN}" >&2; exit 1; }
SUDOERS_FILE="/etc/sudoers.d/yunhan-deploy"
cat > "${SUDOERS_FILE}.tmp" <<SUDOERS
# 由 yunhan-deploy/scripts/bootstrap.sh 生成
# 只允许 ${DEPLOY_USER} 免密执行 nginx 配置校验与重载（scripts/deploy.sh 用到）
${DEPLOY_USER} ALL=(root) NOPASSWD: ${NGINX_BIN} -t, ${SYSTEMCTL_BIN} reload nginx
SUDOERS
chmod 440 "${SUDOERS_FILE}.tmp"
visudo -cf "${SUDOERS_FILE}.tmp"
mv "${SUDOERS_FILE}.tmp" "${SUDOERS_FILE}"
echo "  已写入 ${SUDOERS_FILE}"

echo "[6/8] 防火墙（22 / 80 / 443）..."
ufw allow OpenSSH
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable
ufw status numbered

echo "[7/8] nginx 与证书续期钩子..."
mkdir -p /var/www/certbot
install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh <<'HOOK'
#!/usr/bin/env bash
systemctl reload nginx
HOOK
chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable --now nginx

echo "[8/8] 交换空间（4G 内存建议 2G swap）..."
if ! swapon --show | grep -q .; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  echo "  swap 已创建"
else
  echo "  swap 已存在，跳过"
fi
cat > /etc/sysctl.d/99-yunhan.conf <<'SYSCTL'
vm.swappiness=10
SYSCTL
sysctl --system >/dev/null

echo "==> 初始化完成"
cat <<DONE

下一步（按 README「首次上线」顺序）：
  1) 确认本仓库已在 ${DEPLOY_ROOT} 且属主为 ${DEPLOY_USER}：
       sudo chown -R ${DEPLOY_USER}:${DEPLOY_USER} ${DEPLOY_ROOT}
  2) 确认 ${DEPLOY_HOME}/.ssh/authorized_keys 中有 CI 部署公钥
     （本脚本通过 DEPLOY_PUBKEY 写入；未传则手动 echo '<公钥>' | sudo tee -a 该文件）
  3) 以 deploy 身份填写 .env（服务器上唯一允许的手工改动）：
       sudo -iu ${DEPLOY_USER}
       cd ${DEPLOY_ROOT}
       cp .env.example .env && chmod 600 .env && vim .env
       exit
  4) 回到 root 会话，签发证书并建立 nginx 符号链接（每个域名一次）：
       cd ${DEPLOY_ROOT}
       sudo ./scripts/setup-ssl.sh www.yunhanxx.com
       sudo ./scripts/setup-ssl.sh admin.yunhanxx.com
       sudo ./scripts/setup-ssl.sh spar.yunhanxx.com
  5) GitHub 仓库配置 Secrets（DEPLOY_HOST / DEPLOY_SSH_KEY），在 Actions 触发三个 Deploy workflow
  6) 确认 deploy 私钥能直接登录本机、且 Actions 部署至少成功一次后，再禁用 root 登录：
       sudo ./scripts/harden-ssh.sh
DONE
