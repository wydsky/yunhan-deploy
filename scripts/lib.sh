#!/usr/bin/env bash
# ==============================================================================
#  公共函数库（被 scripts/deploy.sh / recover.sh / selfcheck.sh source，不要直接执行）
# ------------------------------------------------------------------------------
#  依赖调用方先设置 ROOT_DIR、APP，并 source .env；函数内使用 apps.conf 解析出的全局变量：
#    SERVICES[]  DOMAIN  PORT  HEALTH_PATH
# ==============================================================================

# 从 apps.conf 读取应用配置，填充全局变量；未知应用返回 1
load_app_config() {
  local apps_conf="${ROOT_DIR}/apps.conf"
  APP_SERVICES=""
  APP_DOMAIN=""
  APP_PORT_VAR=""
  APP_PORT_DEFAULT=""
  APP_HEALTH_PATH=""
  if [ -f "$apps_conf" ]; then
    local _app _services _domain _port_var _port_default _health
    while IFS='|' read -r _app _services _domain _port_var _port_default _health; do
      case "$_app" in
        ''|'#'*) continue ;;
      esac
      if [ "$_app" = "$APP" ]; then
        APP_SERVICES="$_services"
        APP_DOMAIN="$_domain"
        APP_PORT_VAR="$_port_var"
        APP_PORT_DEFAULT="$_port_default"
        APP_HEALTH_PATH="$_health"
        break
      fi
    done < "$apps_conf"
  fi
  if [ -z "$APP_SERVICES" ] || [ -z "$APP_DOMAIN" ]; then
    echo "未知应用：${APP:-（空）}。可用应用（apps.conf）：" >&2
    sed -n 's/^\([a-z0-9][a-z0-9-]*\)|.*/  - \1/p' "$apps_conf" >&2 2>/dev/null || true
    return 1
  fi
  read -r -a SERVICES <<< "$APP_SERVICES"
  DOMAIN="$APP_DOMAIN"
  if [ -n "$APP_PORT_VAR" ]; then
    PORT="${!APP_PORT_VAR:-$APP_PORT_DEFAULT}"
  else
    PORT="$APP_PORT_DEFAULT"
  fi
  HEALTH_PATH="$APP_HEALTH_PATH"
}

# 直连容器端口健康检查（轮询，默认 60 秒）
wait_healthy() {
  local label="${1:-容器}"
  local tries="${HEALTH_TRIES:-60}"
  local i
  for i in $(seq 1 "$tries"); do
    if curl -fsS -o /dev/null --max-time 3 "http://127.0.0.1:${PORT}${HEALTH_PATH}" 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  echo "!! [${label}] 健康检查失败：http://127.0.0.1:${PORT}${HEALTH_PATH}（已轮询 ${tries}s）" >&2
  return 1
}

# 该应用的宿主机 nginx 站点是否已就绪托管（仓库配置存在 + 证书存在 + conf.d 符号链接存在）
nginx_managed() {
  [ -f "nginx/conf.d/${APP}.conf" ] \
    && [ -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ] \
    && [ -L "/etc/nginx/conf.d/${APP}.conf" ]
}

# 经宿主机 nginx 的 HTTPS 可访问性自检（强制解析到 127.0.0.1，验证 TLS 证书 + 反代 + 后端全链路）
check_via_nginx() {
  local label="${1:-公网入口}"
  if curl -fsS -o /dev/null --max-time 5 \
      --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}${HEALTH_PATH}" 2>/dev/null; then
    return 0
  fi
  echo "!! [${label}] 经宿主机 nginx 的 HTTPS 自检失败：https://${DOMAIN}${HEALTH_PATH}（--resolve -> 127.0.0.1）" >&2
  return 1
}

# 恢复部署前的 nginx 配置备份（由 workflow 在 rsync 前写入 state/nginx-prev），并校验 + reload nginx
restore_nginx_backup() {
  local backup="${ROOT_DIR}/state/nginx-prev"
  if [ ! -d "$backup" ]; then
    echo "    （未找到 state/nginx-prev 备份，跳过 nginx 配置恢复）" >&2
    return 1
  fi
  echo "==> 恢复部署前的 nginx 配置：state/nginx-prev -> nginx/"
  if command -v rsync >/dev/null 2>&1; then
    rsync -a --delete "${backup}/" "${ROOT_DIR}/nginx/"
  else
    rm -rf "${ROOT_DIR}/nginx" && cp -a "$backup" "${ROOT_DIR}/nginx"
  fi
  if ! sudo -n /usr/sbin/nginx -t >/dev/null 2>&1; then
    echo "!! 恢复备份后 nginx -t 仍失败，请人工检查 /etc/nginx" >&2
    return 1
  fi
  if ! sudo -n /usr/bin/systemctl reload nginx; then
    echo "!! nginx reload 失败，请人工检查 nginx 服务状态" >&2
    return 1
  fi
  echo "    nginx 配置已恢复到部署前版本并 reload"
  return 0
}

# 时间戳（用于 state/<app>.history）
now_ts() {
  date -Iseconds 2>/dev/null || date
}
