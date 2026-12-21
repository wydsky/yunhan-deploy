#!/usr/bin/env bash
# ==============================================================================
#  敏感信息门禁（本地自检 / GitHub Actions 通用）
#  ------------------------------------------------------------------------------
#  用法（在任意目录执行均可，脚本会切到仓库根目录）：
#    bash scripts/secret-scan.sh              # 扫描当前被 Git 跟踪的工作区文件
#    bash scripts/secret-scan.sh --history    # 额外扫描全部提交历史（防止旧提交残留）
#  退出码：0 = 未发现疑似敏感信息；1 = 发现问题（逐条列出 文件:行号）
#  说明：本仓库是 Public，任何真实密钥、口令、私钥、令牌、服务器 IP 都不得入库。
#        真实值只放两处：服务器 /opt/yunhan-deploy/.env（600）与 GitHub Actions Secrets。
# ==============================================================================
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SCAN_HISTORY=0
[ "${1:-}" = "--history" ] && SCAN_HISTORY=1

FAIL=0
report() { echo "  ✗ $*"; FAIL=1; }

# ------------------------------------------------------------------------------
# 1) 内容特征（高置信度，避免误报）
# ------------------------------------------------------------------------------
PATTERNS=(
  '-----BEGIN [A-Z ]*PRIVATE KEY-----[[:space:]]*$'
  '-----BEGIN [A-Z ]*PRIVATE KEY-----(\\\\n|\\n)[A-Za-z0-9+/]{20,}'
  'ssh-(ed25519|rsa|dss)[[:space:]]+AAAA[A-Za-z0-9+/]{30,}'
  '(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}'
  'github_pat_[A-Za-z0-9_]{20,}'
  'AKIA[0-9A-Z]{16}'
  'LTAI[0-9A-Za-z]{14,}'
  'sk-[A-Za-z0-9_-]{20,}'
  'xox[baprs]-[A-Za-z0-9-]{10,}'
  'glpat-[A-Za-z0-9_-]{20,}'
  'AIza[0-9A-Za-z_-]{30,}'
  '(postgres|postgresql|mysql|redis|mongodb)://[A-Za-z0-9_.-]+:[A-Za-z0-9_.@%!-]{6,}@'
)

# ------------------------------------------------------------------------------
# 2) 禁止入库的文件名
# ------------------------------------------------------------------------------
is_forbidden_name() {
  local f="$1" base="${1##*/}"
  case "$f" in
    .env.example|*/.env.example) return 1 ;;   # 仅允许模板
  esac
  case "$base" in
    *.pub) return 1 ;;                         # 公钥可以公开
  esac
  case "$base" in
    .env|.env.*|*.pem|*.key|*.p12|*.pfx|*.jks|*.crt|*.cer|*.dump|*.backup|\
    id_rsa|id_rsa.*|id_ed25519|id_ed25519.*|id_ecdsa|id_ecdsa.*) return 0 ;;
  esac
  return 1
}

# ------------------------------------------------------------------------------
# 3) 扫描工作区（已跟踪文件）
# ------------------------------------------------------------------------------
echo "[1/3] 检查被跟踪的文件名..."
tracked_count=0
while IFS= read -r f; do
  [ -z "$f" ] && continue
  tracked_count=$((tracked_count + 1))
  if is_forbidden_name "$f"; then
    report "禁止入库的文件：${f}（请 git rm --cached 并加入 .gitignore）"
  fi
done < <(git ls-files)

echo "[2/3] 检查工作区文件内容（${tracked_count} 个文件）..."
while IFS= read -r f; do
  [ -z "$f" ] && continue
  for pat in "${PATTERNS[@]}"; do
    if hits=$(grep -nIE -- "$pat" -- "$f" 2>/dev/null); then
      while IFS= read -r line; do
        report "疑似敏感内容（${pat}）：${f}:${line}"
      done <<< "$hits"
    fi
  done
done < <(git ls-files)

# .env.example 中口令 / 密钥 / 令牌类变量必须留空（不能带默认弱口令）
if [ -f .env.example ]; then
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"
    val="${line#*=}"
    case "$key" in
      *PASSWORD*|*SECRET*|*TOKEN*|*PRIVATE_KEY*)
        if [ -n "$val" ]; then
          report ".env.example 中 ${key} 必须留空，不得写真实值或默认值"
        fi
        ;;
    esac
  done < .env.example
fi

# ------------------------------------------------------------------------------
# 4) 扫描提交历史（可选）
# ------------------------------------------------------------------------------
if [ "$SCAN_HISTORY" = 1 ]; then
  echo "[3/3] 检查提交历史（全部 commit 的文件名与内容）..."
  commit_count=0
  while IFS= read -r c; do
    [ -z "$c" ] && continue
    commit_count=$((commit_count + 1))
    while IFS= read -r f; do
      [ -z "$f" ] && continue
      if is_forbidden_name "$f"; then
        report "历史提交 ${c:0:12} 曾包含禁止入库的文件：${f}"
      fi
    done < <(git ls-tree -r --name-only "$c" 2>/dev/null)
    for pat in "${PATTERNS[@]}"; do
      if hits=$(git grep -nIE -- "$pat" "$c" -- . 2>/dev/null | head -5); then
        while IFS= read -r line; do
          [ -z "$line" ] && continue
          report "历史提交 ${c:0:12} 疑似敏感内容（${pat}）：${line}"
        done <<< "$hits"
      fi
    done
  done < <(git rev-list --all)
  echo "  已检查 ${commit_count} 个提交"
else
  echo "[3/3] 跳过提交历史（加 --history 可扫描全部历史）"
fi

echo
if [ "$FAIL" -ne 0 ]; then
  echo "❌ 发现疑似敏感信息，已阻止。请移除后重新提交（如已推送，需同时清理历史）。" >&2
  exit 1
fi
echo "✅ 未发现敏感信息（工作区 ${tracked_count} 个被跟踪文件）。"
