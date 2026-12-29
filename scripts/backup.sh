#!/usr/bin/env bash
# ==============================================================================
#  全局数据备份（以 deploy 用户运行；由 Backup workflow 定时 / 手动调用）
#  用法：bash scripts/backup.sh
# ------------------------------------------------------------------------------
#  备份到 ${BACKUP_DIR:-/var/backups/yunhan}（目录由 bootstrap.sh 创建，属主 deploy，700）：
#    1) PostgreSQL 各业务库：pg_dump -Fc（自定义格式，可用 pg_restore 恢复）
#    2) Redis 快照：redis-cli SAVE 后导出 dump.rdb（容器运行时）
#    3) 上传文件数据卷：docker volume -> tar.gz
#    4) .env：权限 600（含密钥，注意保管，勿外传）
#  保留天数：${BACKUP_KEEP_DAYS:-14}（0 = 不清理）；过期文件自动删除
#  可配置变量（写在服务器 /opt/yunhan-deploy/.env；不写则用默认值）：
#    BACKUP_DIR=/var/backups/yunhan
#    BACKUP_KEEP_DAYS=14
#    BACKUP_PG_DBS="yunhan_admin yunhan_spar yunhan_orderly"                # 新增应用库名记得追加
#    BACKUP_UPLOAD_VOLUMES="yunhan-admin-upload yunhan-spar-upload yunhan-orderly-upload"
#  说明：
#    - 备份只写服务器本机 /var/backups/yunhan；尚未接入异地/对象存储
#    - 任一备份项失败，脚本返回非 0（Backup workflow 会报红）
#    - 脚本本身不修改业务容器，只读数据 + SAVE 生成 RDB
# ==============================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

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

BACKUP_DIR="${BACKUP_DIR:-/var/backups/yunhan}"
BACKUP_KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"
if [ -z "${BACKUP_PG_DBS:-}" ]; then
  BACKUP_PG_DBS="${ADMIN_DB_NAME:-yunhan_admin} ${SPAR_DB_NAME:-yunhan_spar} ${ORDERLY_DB_NAME:-yunhan_orderly}"
fi
if [ -z "${BACKUP_UPLOAD_VOLUMES:-}" ]; then
  BACKUP_UPLOAD_VOLUMES="yunhan-admin-upload yunhan-spar-upload yunhan-orderly-upload"
fi
case "$BACKUP_KEEP_DAYS" in
  ''|*[!0-9]*)
    echo "BACKUP_KEEP_DAYS 必须是非负整数（当前：${BACKUP_KEEP_DAYS}）" >&2
    exit 1
    ;;
esac

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR" 2>/dev/null || true

TS="$(date +%Y%m%d-%H%M%S)"
FAILED=0
TMP_FILES=()
cleanup() {
  local f
  for f in ${TMP_FILES[@]+"${TMP_FILES[@]}"}; do
    [ -n "$f" ] && rm -f "$f"
  done
}
trap cleanup EXIT

fail_item() {
  echo "!! $*" >&2
  FAILED=1
}

echo "==> 开始备份：$(date '+%F %T %Z')  目标目录：${BACKUP_DIR}"

# ---- 1) PostgreSQL ----
PG_CONTAINER="${POSTGRES_CONTAINER:-yunhan-postgres}"
PG_USER="${POSTGRES_USER:-yunhan}"
if docker ps --format '{{.Names}}' | grep -qx "$PG_CONTAINER"; then
  for db in $BACKUP_PG_DBS; do
    echo "  - PostgreSQL 库 ${db} ..."
    tmp="${BACKUP_DIR}/.tmp-${TS}-postgres-${db}"
    out="${BACKUP_DIR}/postgres-${db}-${TS}.dump"
    TMP_FILES+=("$tmp")
    if docker exec "$PG_CONTAINER" pg_dump -U "$PG_USER" -Fc -d "$db" > "$tmp" && [ -s "$tmp" ]; then
      mv "$tmp" "$out"
      echo "    -> $(basename "$out")（$(du -h "$out" | cut -f1)）"
    else
      rm -f "$tmp"
      fail_item "pg_dump 失败：${db}"
    fi
  done
else
  fail_item "PostgreSQL 容器 ${PG_CONTAINER} 未运行，无法备份数据库"
fi

# ---- 2) Redis ----
if docker ps --format '{{.Names}}' | grep -qx 'yunhan-redis'; then
  echo "  - Redis 快照 ..."
  tmp="${BACKUP_DIR}/.tmp-${TS}-redis.rdb"
  out="${BACKUP_DIR}/redis-${TS}.rdb"
  TMP_FILES+=("$tmp")
  if docker exec yunhan-redis redis-cli -a "${REDIS_PASSWORD:-}" --no-auth-warning SAVE >/dev/null 2>&1 \
     && docker cp yunhan-redis:/data/dump.rdb "$tmp" >/dev/null 2>&1 && [ -s "$tmp" ]; then
    mv "$tmp" "$out"
    echo "    -> $(basename "$out")（$(du -h "$out" | cut -f1)）"
  else
    rm -f "$tmp"
    fail_item "Redis 备份失败"
  fi
else
  echo "  - Redis 容器未运行，跳过 Redis 快照"
fi

# ---- 3) 上传文件数据卷 ----
for vol in $BACKUP_UPLOAD_VOLUMES; do
  echo "  - 上传卷 ${vol} ..."
  if ! docker volume inspect "$vol" >/dev/null 2>&1; then
    echo "    （数据卷 ${vol} 不存在，跳过）"
    continue
  fi
  tmp_name=".tmp-${TS}-uploads-${vol}.tgz"
  out="${BACKUP_DIR}/uploads-${vol}-${TS}.tgz"
  if docker run --rm -v "${vol}:/data:ro" -v "${BACKUP_DIR}:/backup" alpine:3.20 \
       tar czf "/backup/${tmp_name}" -C /data . >/dev/null 2>&1 && [ -s "${BACKUP_DIR}/${tmp_name}" ]; then
    mv "${BACKUP_DIR}/${tmp_name}" "$out"
    echo "    -> $(basename "$out")（$(du -h "$out" | cut -f1)）"
  else
    rm -f "${BACKUP_DIR}/${tmp_name}"
    fail_item "上传卷备份失败：${vol}"
  fi
done

# ---- 4) .env ----
echo "  - .env ..."
if install -m 600 .env "${BACKUP_DIR}/env-${TS}.bak"; then
  echo "    -> env-${TS}.bak（含密钥，权限 600，注意保管）"
else
  fail_item ".env 备份失败"
fi

# ---- 5) 清理过期备份 ----
if [ "$BACKUP_KEEP_DAYS" -gt 0 ]; then
  echo "==> 清理超过 ${BACKUP_KEEP_DAYS} 天的旧备份"
  find "$BACKUP_DIR" -maxdepth 1 -type f \
    \( -name 'postgres-*.dump' -o -name 'redis-*.rdb' -o -name 'uploads-*.tgz' -o -name 'env-*.bak' \) \
    -mtime +"$BACKUP_KEEP_DAYS" -print -delete 2>/dev/null | sed 's/^/    已删除过期备份：/' || true
fi

echo "==> 当前备份目录（最近 12 项）："
ls -lht "$BACKUP_DIR" | head -n 12 || true

if [ "$FAILED" -ne 0 ]; then
  echo "!! 备份存在失败项，请查看上方日志" >&2
  exit 1
fi
echo "==> 备份完成（${TS}），全部备份项成功"
