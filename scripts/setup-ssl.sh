#!/usr/bin/env bash
# ==============================================================================
#  域名 HTTPS 证书签发 + nginx 站点挂载（仅 root 执行）
# ------------------------------------------------------------------------------
#  做什么：
#    1) 建立基础符号链接：/etc/nginx/conf.d/00-default.conf（ACME 兜底）、
#       /etc/nginx/snippets/yunhan-ssl.conf（通用 TLS 参数）
#    2) 对目标域名：没有证书则用 webroot 方式向 Let's Encrypt 签发；
#       建立 /etc/nginx/conf.d/<app>.conf -> 本仓库 nginx/conf.d/<app>.conf 符号链接；
#       nginx -t 通过后 reload（失败会撤销本次新建的链接）
#  已存在证书且符号链接正确时直接跳过（幂等，可反复调用）。
#
#  用法：
#    手工（服务器 · root）：
#      sudo ./scripts/setup-ssl.sh <域名>     # 只确保该域名（必须已在 apps.conf 注册）
#      sudo ./scripts/setup-ssl.sh --all      # 确保 apps.conf 里所有域名（已就绪的跳过）
#    自动化（GitHub Actions 经 install-ssl-helper.sh 安装后的 root 辅助脚本）：
#      sudo -n /usr/local/sbin/yunhan-setup-ssl <域名|--all>
#      由 scripts/deploy.sh（应用部署时按需补证书）与 .github/workflows/setup-ssl.yml 调用
#
#  依赖：nginx 已运行、80 端口可达、域名已解析到本机；邮箱取 .env 的 ACME_EMAIL
#  注意：更新本文件后需在服务器以 root 重跑一次 scripts/install-ssl-helper.sh，
#        把新版本同步到 /usr/local/sbin/yunhan-setup-ssl。
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/../apps.conf" ]; then
  # 直接在仓库内执行（/opt/yunhan-deploy/scripts/setup-ssl.sh）
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
else
  # 作为已安装的 root 辅助脚本执行（/usr/local/sbin/yunhan-setup-ssl）
  ROOT_DIR="${YUNHAN_DEPLOY_DIR:-/opt/yunhan-deploy}"
fi
cd "$ROOT_DIR"

if [ "$(id -u)" -ne 0 ]; then
  echo "需要 root 权限：sudo $0 ${1:-<域名>}（自动化请通过 GitHub Actions 的 Setup SSL 或应用 Deploy）" >&2
  exit 1
fi

TARGET="${1:-}"
if [ "$TARGET" = "--all" ] || [ "$TARGET" = "all" ]; then
  TARGET=""
fi

DOMAIN_RE='^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'
APP_RE='^[a-z0-9][a-z0-9-]*$'
if [ -n "$TARGET" ] && ! [[ "$TARGET" =~ $DOMAIN_RE ]]; then
  echo "非法域名参数：${TARGET}" >&2
  exit 1
fi

command -v certbot >/dev/null 2>&1 || { echo "缺少 certbot（apt-get install -y certbot）" >&2; exit 1; }
[ -f "${ROOT_DIR}/apps.conf" ] || { echo "缺少 ${ROOT_DIR}/apps.conf" >&2; exit 1; }
[ -d "${ROOT_DIR}/nginx/conf.d" ] || { echo "缺少 ${ROOT_DIR}/nginx/conf.d" >&2; exit 1; }

# ACME 邮箱：只提取 .env 中的 ACME_EMAIL，不 source 整份 .env
EMAIL=""
if [ -f "${ROOT_DIR}/.env" ]; then
  EMAIL="$(grep -E '^ACME_EMAIL=' "${ROOT_DIR}/.env" 2>/dev/null | tail -n1 | cut -d= -f2- | tr -d '\r' || true)"
fi
EMAIL="${EMAIL:-${ACME_EMAIL:-}}"
q="'"
EMAIL="${EMAIL#\"}"; EMAIL="${EMAIL%\"}"
EMAIL="${EMAIL#${q}}"; EMAIL="${EMAIL%${q}}"
if [ -z "$EMAIL" ] || [ "$EMAIL" = "admin@example.com" ]; then
  echo "请先在 ${ROOT_DIR}/.env 设置真实 ACME_EMAIL（当前为空或示例值）" >&2
  exit 1
fi

# 基础 ACME / TLS 配置（仅当链接缺失或指向变化时 reload）
ensure_base() {
  local changed=0 link target
  mkdir -p /var/www/certbot /etc/nginx/snippets /etc/nginx/conf.d
  link="/etc/nginx/conf.d/00-default.conf"
  target="${ROOT_DIR}/nginx/conf.d/00-default.conf"
  if [ "$(readlink "$link" 2>/dev/null || true)" != "$target" ]; then
    ln -sfn "$target" "$link"; changed=1
  fi
  link="/etc/nginx/snippets/yunhan-ssl.conf"
  target="${ROOT_DIR}/nginx/snippets/ssl-params.conf"
  if [ "$(readlink "$link" 2>/dev/null || true)" != "$target" ]; then
    ln -sfn "$target" "$link"; changed=1
  fi
  if [ "$changed" -eq 1 ]; then
    echo "==> 建立基础 nginx 链接（00-default / ssl-params）并 reload"
    nginx -t
    systemctl reload nginx
  fi
}

# 确保单个应用的域名证书与站点符号链接
ensure_one() {
  local app="$1" domain="$2"
  local conf="${ROOT_DIR}/nginx/conf.d/${app}.conf"
  local link="/etc/nginx/conf.d/${app}.conf"
  local cert="/etc/letsencrypt/live/${domain}/fullchain.pem"

  if [ ! -f "$conf" ]; then
    echo "!! ${app}: 缺少站点配置 ${conf}" >&2
    return 1
  fi

  if [ -f "$cert" ] && [ -L "$link" ] && [ "$(readlink "$link" 2>/dev/null || true)" = "$conf" ]; then
    echo "  [OK] ${domain}（证书与 nginx 站点链接已就绪，跳过）"
    return 0
  fi

  if [ -f "$cert" ]; then
    echo "==> 证书已存在，跳过签发：${cert}"
  else
    # 签发前预检 DNS：域名无 A 记录时 certbot 必报 NXDOMAIN（且消耗 Let's Encrypt 失败配额），
    # 这里直接拦截并给出中文提示，避免误导为 nginx/防火墙问题。
    local resolved=""
    if command -v getent >/dev/null 2>&1; then
      resolved="$(getent ahostsv4 "$domain" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' | sed 's/ $//' || true)"
    elif command -v dig >/dev/null 2>&1; then
      resolved="$(dig +short A "$domain" 2>/dev/null | grep -E '^[0-9.]+$' | sort -u | tr '\n' ' ' | sed 's/ $//' || true)"
    else
      resolved="__skip__"
    fi
    if [ -z "$resolved" ]; then
      echo "!! ${domain} 无法解析（DNS 查不到 A 记录，NXDOMAIN）。" >&2
      echo "   请在域名解析控制台添加记录：  类型 A   主机记录 <子域名前缀>   记录值 <服务器公网 IP>" >&2
      echo "   生效后用 nslookup ${domain} 确认，再重试；本次未调用 certbot，也未改动 nginx 站点配置。" >&2
      return 1
    fi
    [ "$resolved" = "__skip__" ] || echo "    域名解析：${domain} → ${resolved}"
    echo "==> 使用 webroot 签发证书：${domain}"
    if ! certbot certonly --webroot -w /var/www/certbot \
      -d "$domain" \
      --email "$EMAIL" \
      --agree-tos --no-eff-email --non-interactive; then
      echo "!! certbot 签发失败：${domain}" >&2
      echo "   若报 NXDOMAIN：DNS 记录未生效（刚加的记录需等几分钟，或解析到了其他主机）" >&2
      echo "   若报 403/连接失败：本机 80 端口未放行或被拦截（确认安全组与 nginx 运行中）" >&2
      echo "   若报 rate limit：Let's Encrypt 失败次数超限，需等待 1 小时后重试" >&2
      return 1
    fi
  fi

  local had_link=0 prev_target=""
  if [ -L "$link" ]; then
    had_link=1; prev_target="$(readlink "$link" 2>/dev/null || true)"
  elif [ -e "$link" ]; then
    had_link=1; prev_target="$link"
  fi

  ln -sfn "$conf" "$link"
  if ! nginx_out="$(nginx -t 2>&1)"; then
    echo "$nginx_out" >&2
    echo "!! nginx -t 失败，撤销站点链接：${link}" >&2
    if [ "$had_link" -eq 1 ] && [ -n "$prev_target" ]; then
      ln -sfn "$prev_target" "$link"
    else
      rm -f "$link"
    fi
    nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1 || true
    return 1
  fi
  systemctl reload nginx
  echo "==> 完成：${domain}（已挂载 ${link} -> ${conf}）"
}

echo "==> 检查基础 ACME / TLS 配置（${ROOT_DIR}）"
ensure_base

matched=0
while IFS='|' read -r app _services domain _rest; do
  case "$app" in
    ''|'#'*) continue ;;
  esac
  if ! [[ "$app" =~ $APP_RE ]]; then
    echo "!! 跳过 apps.conf 中非法应用名：${app}" >&2
    continue
  fi
  if ! [[ "$domain" =~ $DOMAIN_RE ]]; then
    echo "!! 跳过 ${app}: 非法域名 ${domain}" >&2
    continue
  fi
  if [ -n "$TARGET" ] && [ "$domain" != "$TARGET" ]; then
    continue
  fi
  matched=$((matched + 1))
  if ! ensure_one "$app" "$domain"; then
    echo "!! ${domain} 证书签发 / nginx 挂载失败" >&2
    exit 1
  fi
done < "${ROOT_DIR}/apps.conf"

if [ "$matched" -eq 0 ]; then
  if [ -n "$TARGET" ]; then
    echo "域名 ${TARGET} 未在 apps.conf 注册（或未配置对应 nginx 站点）" >&2
    echo "请先在 apps.conf 追加一行，并在 nginx/conf.d/<app>.conf 写入 server_name ${TARGET};" >&2
  else
    echo "apps.conf 里没有任何可处理的域名" >&2
  fi
  exit 1
fi

echo "==> 全部完成（本次处理 ${matched} 个域名）"
echo "    自动续期由 certbot.timer 负责（systemctl list-timers | grep certbot）"
