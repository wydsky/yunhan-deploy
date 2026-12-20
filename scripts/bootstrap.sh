#!/usr/bin/env bash
# ==============================================================================
#  云瀚服务器一次性初始化（Ubuntu 22.04 / 24.04）
#  安装 docker、nginx、certbot，放行 22/80/443，配置 2G swap
#
#  用法：sudo ./scripts/bootstrap.sh
#  注意：如 SSH 不是 22 端口，先改本脚本里的 `ufw allow OpenSSH` 为实际端口再执行
# ==============================================================================
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 sudo 运行：sudo $0" >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

echo "[1/7] 安装基础软件（nginx / certbot / rsync / ufw）..."
apt-get update -y
apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg rsync nginx certbot ufw

echo "[2/7] 安装 Docker（含 compose 插件）..."
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
  sh /tmp/get-docker.sh --mirror Aliyun
  rm -f /tmp/get-docker.sh
fi
systemctl enable --now docker
docker --version
docker compose version

echo "[3/7] 准备目录与证书自动续期钩子 ..."
mkdir -p /opt/yunhan-deploy /var/www/certbot
mkdir -p /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh <<'HOOK'
#!/usr/bin/env bash
systemctl reload nginx
HOOK
chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh

echo "[4/7] 防火墙（22 / 80 / 443）..."
ufw allow OpenSSH
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable
ufw status numbered

echo "[5/7] nginx..."
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable --now nginx

echo "[6/7] 交换空间（4G 内存建议 2G swap）..."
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

echo "[7/7] 完成"
cat <<'DONE'

下一步：
  1) 把本仓库放到 /opt/yunhan-deploy（git clone 或 rsync），并把目录属主改为部署用户
  2) cp .env.example .env 并填写 IMAGE_REGISTRY；设置 ACME_EMAIL
  3) 首次签发证书（每个域名一次，先确保 DNS 已解析到本机）：
     sudo ./scripts/setup-ssl.sh www.yunhanxx.com
     sudo ./scripts/setup-ssl.sh admin.yunhanxx.com
     sudo ./scripts/setup-ssl.sh spar.yunhanxx.com
  4) 触发 GitHub Actions（Deploy yunhan-web / Deploy yunhan-admin / Deploy yunhan-spar），
     或手动：sudo ./scripts/deploy.sh <app> <tag>
DONE
