#!/usr/bin/env bash
# ==============================================================================
#  资源水位巡检（只读；服务器 · deploy 用户执行）
#  ------------------------------------------------------------------------------
#  用途：4C4G 单机跑多个演示应用时，快速查看宿主机内存/swap、各容器实时占用与上限。
#  用法：bash scripts/resource-report.sh
#  判定：available 持续 < 500MB 或 swap 持续增长 → 升配 / 调 .env 的资源上限
#        MemUsage 长期贴近上限（如 API 接近 384MB）→ 排查该应用或调高 API_MEM_LIMIT
# ==============================================================================
set -euo pipefail

echo "== 宿主机内存 / swap（MiB；关注 available、Swap used）=="
free -m
echo

echo "== 根分区磁盘 =="
df -h /
echo

echo "== 容器实时资源（MemUsage 为「已用 / 上限」；PIDs 异常增长需排查）=="
docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.PIDs}}'
echo

echo "== 容器状态（关注 Restarting / unhealthy）=="
docker ps --format 'table {{.Names}}\t{{.Status}}'
