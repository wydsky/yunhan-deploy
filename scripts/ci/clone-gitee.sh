#!/usr/bin/env bash
# ==============================================================================
# CI 专用：从 Gitee 拉取业务源码（GitHub Actions 构建阶段调用）
#
# 用法：bash scripts/ci/clone-gitee.sh <repo> <ref> <dest> [owner]
#   repo   仓库名（如 yunhan-admin），地址固定为 https://gitee.com/<owner>/<repo>.git
#   ref    分支 / tag / commit（默认 main）
#   dest   克隆到本地哪个目录（先清空再拉）
#   owner  Gitee 命名空间，默认 yunhaninfo
#
# 认证：GitHub 仓库 → Settings → Secrets and variables → Actions 配置
#   GITEE_USER   Gitee 登录用户名（对该仓库有读取权限的账号）
#   GITEE_TOKEN  Gitee 私人令牌（Gitee → 设置 → 安全设置 → 私人令牌，权限勾选 projects）
#
# 凭据走 `git -c http.extraHeader=Authorization: Basic ...`：
#   - 不进 URL、不写入 .git/config、git 日志里不出现明文 token
#   - GitHub Actions 会自动给 secret 打码，脚本内再对 base64 串 ::add-mask::
# 未配置凭据时退回匿名克隆（仅公开仓库可用）；GIT_TERMINAL_PROMPT=0 保证失败即退出、不卡交互。
# ==============================================================================
set -euo pipefail

REPO="${1:?用法: clone-gitee.sh <repo> <ref> <dest> [owner]}"
REF="${2:-main}"
DEST="${3:?缺少克隆目标目录}"
OWNER="${4:-yunhaninfo}"
URL="https://gitee.com/${OWNER}/${REPO}.git"

# 禁止 git 弹用户名/密码提示（在 CI 里会一直挂到超时）
export GIT_TERMINAL_PROMPT=0

AUTH_OPTS=()
if [ -n "${GITEE_USER:-}" ] && [ -n "${GITEE_TOKEN:-}" ]; then
  AUTH_B64="$(printf '%s:%s' "${GITEE_USER}" "${GITEE_TOKEN}" | base64 | tr -d '\r\n')"
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    echo "::add-mask::${AUTH_B64}"
  fi
  AUTH_OPTS=(-c "http.extraHeader=Authorization: Basic ${AUTH_B64}")
else
  echo "::warning::未配置 GITEE_USER / GITEE_TOKEN，尝试匿名拉取 ${URL}（仅公开仓库可用）"
fi

rm -rf "${DEST}"
echo "拉取 Gitee 源码：${URL} @ ${REF} -> ${DEST}"
if git "${AUTH_OPTS[@]}" clone --depth 1 --branch "${REF}" "${URL}" "${DEST}"; then
  exit 0
fi

# --branch 不支持任意 commit SHA，退回完整克隆再 checkout
rm -rf "${DEST}"
if ! git "${AUTH_OPTS[@]}" clone "${URL}" "${DEST}"; then
  if [ "${#AUTH_OPTS[@]}" -eq 0 ]; then
    echo "提示：若 ${URL} 是 Gitee 私有仓库，请到 GitHub 仓库 Settings → Secrets and variables → Actions 配置 GITEE_USER 与 GITEE_TOKEN" >&2
  else
    echo "提示：认证拉取失败，请检查 GITEE_USER 是否为 Gitee 登录用户名、GITEE_TOKEN 是否有效且对 ${OWNER}/${REPO} 有读取权限（私人令牌需勾选 projects）" >&2
  fi
  exit 1
fi
git -C "${DEST}" checkout "${REF}"
