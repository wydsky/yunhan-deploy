#!/usr/bin/env bash
# ==============================================================================
# CI 专用：把「构建 / 同步」结果推送到企业微信群机器人（成功、失败都推送）
#
# 调用位置：.github/workflows/deploy*.yml、sync-base.yml 末尾的 notify job
#
# 环境变量：
#   WECOM_WEBHOOK  企业微信群机器人 webhook 完整地址（含 key）
#                  ⚠️ 本仓库是 Public：地址只放 GitHub Actions Secret「WECOM_WEBHOOK」，
#                     禁止写进代码、workflow、文档或提交历史
#   SCENE          任务名称（默认「构建部署」），标题：{SCENE}成功 / 失败 / 已取消
#   TARGET         对象名（可选，如 yunhan-web），拼在标题后：{SCENE}成功：{TARGET}
#   BUILD_RESULT   构建结果（success / failure / cancelled / skipped）
#   BUILD_LABEL    构建结果行的标签（默认「构建」；纯同步类 workflow 可传「同步」）
#   DEPLOY_RESULT  部署结果（可选；没有部署阶段的 workflow 不传）
#   DEPLOY_LABEL   部署结果行的标签（默认「部署」）
#   TAG / REF / ACTOR / RUN_URL  可选的详情行（镜像 tag / 源码 ref / 触发人 / 运行链接）
#
# 退出码：0 = 已发送，或未配置 WECOM_WEBHOOK 时跳过；
#         1 = 发送失败 / 企业微信返回 errcode != 0
# 调用方步骤设置了 continue-on-error: true：通知失败只在日志/Annotations 暴露，
# 不会把已成功/失败的构建结论改色。
# ==============================================================================
set -euo pipefail

if [ -z "${WECOM_WEBHOOK:-}" ]; then
  echo "::warning title=未配置企业微信通知::仓库 Settings → Secrets and variables → Actions 添加 Secret「WECOM_WEBHOOK」（值为企业微信群机器人 webhook 完整地址）；本次跳过通知"
  exit 0
fi

SCENE="${SCENE:-构建部署}"
TARGET="${TARGET:-}"
BUILD_RESULT="${BUILD_RESULT:-}"
DEPLOY_RESULT="${DEPLOY_RESULT:-}"

# 汇总总状态：有任一失败 → failure；否则有取消 → cancelled；全部成功 → success
has_fail=0
has_cancel=0
for r in "$BUILD_RESULT" "$DEPLOY_RESULT"; do
  [ -n "$r" ] || continue
  case "$r" in
    success) ;;
    cancelled) has_cancel=1 ;;
    *) has_fail=1 ;;
  esac
done
if [ "$has_fail" -eq 1 ]; then
  OVERALL="failure"
elif [ "$has_cancel" -eq 1 ]; then
  OVERALL="cancelled"
else
  OVERALL="success"
fi

case "$OVERALL" in
  success)   ICON="✅"; STATE_TEXT="成功";   COLOR="info" ;;
  cancelled) ICON="⏹️"; STATE_TEXT="已取消"; COLOR="comment" ;;
  *)         ICON="❌"; STATE_TEXT="失败";   COLOR="warning" ;;
esac

TITLE="${ICON} ${SCENE}${STATE_TEXT}"
[ -n "$TARGET" ] && TITLE="${TITLE}：${TARGET}"

# 单项结果 → 「文字 + 颜色」
result_text() {
  case "$1" in
    success)   echo "成功|info" ;;
    failure)   echo "失败|warning" ;;
    cancelled) echo "已取消|comment" ;;
    skipped)   echo "已跳过|comment" ;;
    *)         echo "${1:-未执行}|comment" ;;
  esac
}

CONTENT="## ${TITLE}"
append_line() { CONTENT="${CONTENT}"$'\n'"${1}"; }

if [ -n "$BUILD_RESULT" ]; then
  IFS='|' read -r t c < <(result_text "$BUILD_RESULT")
  append_line "> **${BUILD_LABEL:-构建}**：<font color=\"${c}\">${t}</font>"
fi
if [ -n "$DEPLOY_RESULT" ]; then
  IFS='|' read -r t c < <(result_text "$DEPLOY_RESULT")
  append_line "> **${DEPLOY_LABEL:-部署}**：<font color=\"${c}\">${t}</font>"
fi
[ -n "${TAG:-}" ] && append_line "> **镜像 tag**：${TAG}"
[ -n "${REF:-}" ] && append_line "> **源码 ref**：${REF}"
[ -n "${ACTOR:-}" ] && append_line "> **触发人**：${ACTOR}"
if [ -n "${RUN_URL:-}" ]; then
  append_line "> [查看 Actions 运行详情](${RUN_URL})"
fi

# 组装 JSON（用 python3 做转义，避免中文/引号/换行破坏 payload）
if command -v python3 >/dev/null 2>&1; then
  PAYLOAD="$(python3 -c 'import json,sys; print(json.dumps({"msgtype":"markdown","markdown":{"content":sys.argv[1]}}, ensure_ascii=False))' "$CONTENT")"
else
  echo "缺少 python3，无法组装通知 JSON" >&2
  exit 1
fi

RESP="$(curl -sS --max-time 15 -H 'Content-Type: application/json' -d "$PAYLOAD" "$WECOM_WEBHOOK" 2>&1)" || {
  echo "企业微信通知发送失败（网络错误）：${RESP}" >&2
  exit 1
}

if printf '%s' "$RESP" | grep -Eq '"errcode"[[:space:]]*:[[:space:]]*0([^0-9]|$)'; then
  echo "已推送企业微信通知：${SCENE}${STATE_TEXT}${TARGET:+（${TARGET}）}"
  exit 0
fi

echo "企业微信返回异常：${RESP}" >&2
exit 1
