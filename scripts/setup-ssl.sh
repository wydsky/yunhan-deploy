#!/usr/bin/env bash
# ==============================================================================
#  首次签发 Let's Encrypt 证书（webroot 方式）——仅首次初始化时由 root 执行
# ------------------------------------------------------------------------------
#  除签证书外，还在 /etc/nginx 下建立指向 /opt/yunhan-deploy/nginx/ 的符号链接：
#    /etc/nginx/conf.d/00-default.conf
#    /etc/nginx/conf.d/<app>.conf
#    /etc/nginx/snippets/yunhan-ssl.conf
#  之后更新本仓库里的 nginx 配置，经 GitHub Actions 同步并部署即可自动生效；
#  deploy.sh 只需要 nginx -t + reload（deploy 用户经 sudo 白名单执行）。
#
#  用法（root，每个域名一次）：
#    sudo ./scripts/setup-ssl.sh www.yunhanxx.com
#    sudo ./scripts/setup-ssl.sh admin.yunhanxx.com
#    sudo ./scripts/setup-ssl.sh spar.yunhanxx.com
#    新增应用/新域名：先在 apps.conf 注册域名（app|...|新域名|...|...），
#    并在 nginx/conf.d/<app>.conf 写好 server_name，再执行本脚本即可
#  依赖：nginx 已运行、80 端口可达、域名已解析到本机；邮箱取 .env 的 ACME_EMAIL
# ==============================================================================
set -euo pipefail

DOMAIN="${1:-www.yunhanxx.com}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ "$(id -u)" -ne 0 ]; then
  echo "首次签发证书需要 root：sudo $0 $DOMAIN" >&2
  exit 1
fi

# 通过 apps.conf 把域名映射到 nginx/conf.d/<app>.conf（新增应用无需改本脚本）
APPS_CONF="${ROOT_DIR}/apps.conf"
APP_CONF=""
if [ -f "$APPS_CONF" ]; then
  while IFS='|' read -r _app _services _domain _rest; do
    case "$_app" in
      ''|'#'*) continue ;;
    esac
    if [ "$_domain" = "$DOMAIN" ]; then
      if [ -f "nginx/conf.d/${_app}.conf" ]; then
        APP_CONF="${_app}.conf"
      fi
      break
    fi
  done < "$APPS_CONF"
fi
if [ -z "$APP_CONF" ]; then
  echo "域名 ${DOMAIN} 未在 apps.conf 注册（或对应的 nginx/conf.d/<app>.conf 不存在）" >&2
  echo "请先在 apps.conf 追加一行，并在 nginx/conf.d/<app>.conf 写入 server_name ${DOMAIN};" >&2
  echo "详见 docs/新增应用操作手册.md" >&2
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
mkdir -p /var/www/certbot /etc/nginx/snippets
ln -sfn "${ROOT_DIR}/nginx/conf.d/00-default.conf" /etc/nginx/conf.d/00-default.conf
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

echo "==> 建立 nginx 配置符号链接（指向 ${ROOT_DIR}/nginx）"
ln -sfn "${ROOT_DIR}/nginx/snippets/ssl-params.conf" /etc/nginx/snippets/yunhan-ssl.conf
ln -sfn "${ROOT_DIR}/nginx/conf.d/${APP_CONF}" "/etc/nginx/conf.d/${APP_CONF}"
nginx -t
systemctl reload nginx

echo "==> 完成：${DOMAIN}"
echo "    之后更新 ${ROOT_DIR}/nginx/ 下的配置，经 GitHub Actions 同步部署即可生效"
echo "    自动续期由 certbot.timer 负责（systemctl list-timers | grep certbot）"
