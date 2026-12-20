#!/usr/bin/env bash
# ==============================================================================
#  首次签发 Let's Encrypt 证书（webroot 方式）
#  依赖：nginx 已运行、80 端口可达、域名已解析到本机
#
#  用法：sudo ./scripts/setup-ssl.sh <域名>
#  例：  sudo ./scripts/setup-ssl.sh www.yunhanxx.com
#        sudo ./scripts/setup-ssl.sh admin.yunhanxx.com
#        sudo ./scripts/setup-ssl.sh spar.yunhanxx.com
#  每个域名单独执行一次；邮箱取 .env 的 ACME_EMAIL
# ==============================================================================
set -euo pipefail

DOMAIN="${1:-www.yunhanxx.com}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 sudo 运行：sudo $0 $DOMAIN" >&2
  exit 1
fi

EMAIL="${ACME_EMAIL:-}"
if [ -z "$EMAIL" ] && [ -f .env ]; then
  # shellcheck disable=SC1091
  set -a; . ./.env; set +a
  EMAIL="${ACME_EMAIL:-}"
fi
if [ -z "$EMAIL" ] || [ "$EMAIL" = "admin@example.com" ]; then
  echo "请先在 .env 设置真实 ACME_EMAIL（当前为空或示例值）" >&2
  exit 1
fi

echo "==> 安装 80 兜底配置（ACME 校验入口）"
mkdir -p /var/www/certbot
install -m 644 nginx/conf.d/00-default.conf /etc/nginx/conf.d/00-default.conf
nginx -t
systemctl reload nginx

if [ -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]; then
  echo "==> 证书已存在，跳过签发：/etc/letsencrypt/live/${DOMAIN}"
else
  echo "==> 使用 webroot 签发证书：${DOMAIN}"
  certbot certonly --webroot -w /var/www/certbot \
    -d "$DOMAIN" \
    --email "$EMAIL" \
    --agree-tos --no-eff-email --non-interactive
fi

echo "==> 完成。自动续期由 certbot.timer 负责（systemctl list-timers | grep certbot）"
