# yunhan-ems（智慧能源管理系统）+ 两个体验场景上线手册

> 适用场景：服务器已按 [docs/首次上线操作手册.md](./首次上线操作手册.md) 上线过
> `www / admin / spar / orderly`，现在通过本仓库把 **yunhan-ems**（Gitee
> `yunhaninfo/yunhan-ems`）、**yunhan-ems-simulator**（Gitee
> `yunhaninfo/yunhan-ems-simulator`）以及「养殖场能耗管理」「光储充一体化零碳园区」
> 两个真实体验场景接入并上线。
>
> 所有服务器变更走 GitHub Actions；服务器上唯一允许的手工改动仍是
> `/opt/yunhan-deploy/.env`（deploy 身份，权限 600）。
>
> 约定：
> - `本地` = Windows 电脑 Git Bash，仓库 `D:\AIWorkSpace\projects\yunhan-deploy`
> - `服务器 · deploy` = `ssh -i ~/.ssh/yunhan_deploy deploy@<服务器IP>`
> - 证书签发与 nginx 站点挂载已自动化（root 辅助脚本 `/usr/local/sbin/yunhan-setup-ssl`），
>   存量服务器若未安装过，需以 root 一次性执行 `cd /opt/yunhan-deploy && bash scripts/install-ssl-helper.sh`

## 一、架构与关键决策

EMS 与现有 4 个应用有两处不同，已在本仓库落地处理：

1. **关系库复用共享 PostgreSQL 新库 `yunhan_ems`**（不新增 MySQL 容器），Redis 用 db 4。
   - 后端原生支持 PG（`driver="postgresql"` + `sqlx-postgres`），PG 版 40 张 EMS 表齐全；
   - `yunhan-ems` 的 `deploy/demo/demo.py` 已加 PG 兼容层（识别 `postgres://`，MySQL 路径零改动）；
   - 共享 PG 数据卷已初始化，`01-init-databases.sh` 不会再跑，故由 `scripts/ensure-ems-db.sh`
     幂等建库并导入 EMS 的 3 个 PG SQL（快照在 `initdb/postgres/sql/ems/`）。
   - 已修复 EMS PG 版 `01_yunhan_schema.sql` 中两处重复 `CREATE INDEX`（否则全新空库导入中断）。
2. **新增 TDengine 3 时序库**（`127.0.0.1:16041`，768m 上限）：EMS 实时上报、历史时序、
   策略判定依赖它，由一次性 `tdengine-init` 建库 + 建业务账号。

两个体验场景的模拟器以 **headless Web 容器**常驻：共用镜像
`yunhan-ems-simulator`，靠环境变量区分场景 / 项目 / 网关 / 端口，`--auto-connect`
走内网 `http://ems-web:80` 对接 EMS（自举台账 → 签发网关密钥 → WS 下行 → 实时上报）。

```
公网 80/443 ──▶ 宿主机 nginx（TLS 终结）
                  ├─ ems.yunhanxx.com      → 127.0.0.1:10085 ems-web  ─/api/→ ems-api:8090
                  ├─ farm-sim.yunhanxx.com → 127.0.0.1:10086 sim-farm（养殖场）
                  └─ pge-sim.yunhanxx.com  → 127.0.0.1:10087 sim-pge （光储充）
                                                 │  HTTP+WS 内网
                                                 ▼
                        ems-api ──▶ 共享 postgres/yunhan_ems + redis/db4 + tdengine/yunhan_ems
```

## 二、接入清单（本仓库已配置好）

| 位置 | 内容 |
|---|---|
| `apps.conf` | 追加 `yunhan-ems`、`yunhan-farm-sim`、`yunhan-pge-sim` 三行 |
| `docker-compose.yml` | `tdengine` + `tdengine-init` + `ems-upload-init` + `ems-api` + `ems-web` + `sim-farm` + `sim-pge`；新增 3 个数据卷；postgres 段加 `EMS_DB_NAME` |
| `nginx/conf.d/yunhan-ems.conf` 等 3 个 | 各域名 80→443、TLS、WS upgrade 透传、反代对应 127.0.0.1 端口 |
| `.github/workflows/deploy-yunhan-ems.yml` | 构建 `yunhan-ems-api` / `yunhan-ems-web` → 推 TCR → 幂等建库导 PG SQL → `deploy.sh` → `selfcheck.sh` → 失败自动回滚 |
| `.github/workflows/deploy-ems-simulators.yml` | 构建 `yunhan-ems-simulator` → 推 TCR → 部署 `yunhan-farm-sim` 与 `yunhan-pge-sim` |
| `.github/workflows/sync-base.yml` | 默认列表纳入 `tdengine/tdengine:3.3.6.0`、`python:3.13-slim`，并支持带命名空间镜像 |
| `apps/yunhan-ems-simulator/{Dockerfile,entrypoint.sh}` | 模拟器 Linux headless 镜像（编译期装 eframe 的 X11/Wayland/ALSA 头文件，运行时不启 GUI） |
| `scripts/ensure-ems-db.sh` | 幂等建 `yunhan_ems` 库并导入 3 个 PG SQL（已初始化则跳过） |
| `scripts/ems-seed.sh` | 一次性 Python 容器跑 `demo.py create` 导入两场景 → 回填 `project_id` 到 `.env` → 重启模拟器 |
| `initdb/postgres/sql/ems/` | EMS 的 3 个 PG SQL 快照（供 `ensure-ems-db.sh` 导入） |
| `.env.example` | EMS / 模拟器端口与密钥、TDengine 变量、备份清单含 `yunhan_ems` 与 `yunhan-ems-upload` |
| `docs/服务器规划.md`、`README.md` | 端口表、域名表、拓扑与纳管清单同步更新 |

## 三、前置检查（本地 · 浏览器）

1. **TCR 命名空间 `yunhan` 下创建仓库**（个人版不会自动建库）：
   `yunhan-ems-api`、`yunhan-ems-web`、`yunhan-ems-simulator`、`tdengine`、`python`。
2. **Gitee 仓库** `yunhaninfo/yunhan-ems` 与 `yunhaninfo/yunhan-ems-simulator`
   可被 Actions 的 `GITEE_USER` / `GITEE_TOKEN` 读取；确保两仓 `main` 已合并本轮改动
   （EMS 的 `demo.py` PG 适配 + PG schema 重复索引修复、模拟器的两场景模板/剧本）。
3. **DNS 添加 3 条 A 记录** → `<服务器IP>`：
   `ems`、`farm-sim`、`pge-sim`（均属已备案主域 `yunhanxx.com`，无需单独备案）。
   本地 `nslookup ems.yunhanxx.com` 确认生效。

## 四、上线步骤（按顺序）

### 第 1 步：补服务器 `.env`（服务器 · deploy）

```bash
cd /opt/yunhan-deploy
# 生成 3 个独立随机密钥（互不相同，openssl rand -hex 32）
for k in EMS_JWT_SECRET EMS_CHANNEL_SECRET EMS_KEY_WRAP_SECRET; do
  grep -q "^${k}=" .env || echo "${k}=$(openssl rand -hex 32)" >> .env
done
# 端口与源码路径（按 .env.example 对照，避免重复追加）
grep -q '^EMS_WEB_PORT=' .env || echo 'EMS_WEB_PORT=10085' >> .env
grep -q '^FARM_SIM_PORT=' .env || echo 'FARM_SIM_PORT=10086' >> .env
grep -q '^PGE_SIM_PORT=' .env || echo 'PGE_SIM_PORT=10087' >> .env
grep -q '^TDENGINE_REST_PORT=' .env || echo 'TDENGINE_REST_PORT=16041' >> .env
grep -q '^EMS_SRC_DIR=' .env || echo 'EMS_SRC_DIR=/opt/yunhan-ems-src' >> .env
# 确认备份范围包含 yunhan_ems（用 grep -E '^BACKUP_' .env 检查，勿重复追加）
grep '^EMS_' .env
```

> 服务器 `.env` 中 `EMS_TSDB_PASSWORD`、`SIM_WEB_PASSWORD`、`EMS_SEED_PASSWORD`、
> `TSDB_ROOT_PASSWORD` 可留空用 compose 演示兜底；正式开放前请显式设置强口令并改密。

### 第 2 步：服务器检出 yunhan-ems 源码（供 ems-seed.sh 挂载 demo）

```bash
# 服务器 · deploy · 与 Gitee 凭据一致
git clone https://gitee.com/yunhaninfo/yunhan-ems.git /opt/yunhan-ems-src
# 若私有仓库：在 URL 中使用具备读权限的凭据，或先配 deploy key
```

### 第 3 步：同步基础镜像 + 全局配置

本地提交推送本仓库后，到 GitHub Actions 依次手动 Run：

1. **`Sync Base Images`**（把 `tdengine/tdengine:3.3.6.0`、`python:3.13-slim` 等同步到 TCR；
   TCR 控制台需先建好 `tdengine`、`python` 仓库）。
2. **`Deploy Global Config`**（同步 `apps.conf` / `docker-compose.yml` / `nginx/` / `scripts/` /
   `initdb/` / `.env.example` 并校验 compose 语法、`nginx -t`、已部署应用自检）。

> 若 `Deploy Global Config` 失败会自动恢复全局文件，按日志常见是 `.env` 缺必填变量或
> TCR 缺基础镜像；补齐后重跑。

### 第 4 步：部署 EMS 平台

Actions → **`Deploy yunhan-ems`** → Run workflow（`ref=main`）：
- 构建 `yunhan-ems-api` / `yunhan-ems-web` 推 TCR；
- `deploy.sh` 前先跑 `scripts/ensure-ems-db.sh` 建 `yunhan_ems` 库并导入 3 个 PG SQL；
- `deploy.sh` 启动 `ems-api` / `ems-web`（依赖 `tdengine-init` 建库建账号成功），健康自检 +
  `https://ems.yunhanxx.com/api/health` 全链路自检；失败自动回滚。

验证：`https://ems.yunhanxx.com` 打开，账号 `admin / admin123`（演示环境）。

### 第 5 步：导入两个体验场景

```bash
# 服务器 · deploy · /opt/yunhan-deploy
bash scripts/ems-seed.sh
```

脚本会：起一次性 Python 容器连共享 PG + TDengine，执行
`demo.py create --scenario farm-energy` 与 `pv-ess-ev-park`（13 + 10 台设备、历史时序、
阈值联动策略种子），读回两个 `project_id` 回填 `.env` 的 `EMS_FARM_PROJECT_ID` /
`EMS_PGE_PROJECT_ID`。

> 注意：`demo.py` 的 M07 重算步骤以 `admin/admin123` 登录后端，因此演示环境需保持
> `ENFORCE_INITIAL_PASSWORD_CHANGE=false` 且 admin 初始口令未改。

### 第 6 步：部署两个模拟器并验证闭环

Actions → **`Deploy EMS Simulators`** → Run workflow（`ref=main`）：
构建 `yunhan-ems-simulator` 镜像，依次部署 `yunhan-farm-sim`、`yunhan-pge-sim`。

验证闭环：
1. 打开 `https://farm-sim.yunhanxx.com`（`admin/admin123`），确认 13 台设备自举、
   「上行上报」正常；对应 EMS 项目（养殖场）设备台账/实时监控可见数据。
2. 剧本注入舍内温度 35℃ / 氨气 25ppm，等待策略执行器周期（60s）触发
   「高温→开风机/水帘」，EMS 控制任务 `success`，模拟器「最近下行指令」回执成功。
3. 打开 `https://pge-sim.yunhanxx.com`，确认光储充园区空调 `adjust 22℃ cool` 闭环。

## 五、边缘计算网关的部署边界

本仓库（yunhan-deploy）只部署**云端**：EMS API / Web、TDengine、共享 PG/Redis，以及两个演示用模拟器容器。
**`edge/` 边缘计算网关不部署在云端服务器上**，它是现场设备上的独立二进制（与 `api/` 平级、独立 Cargo workspace）：

| 形态 | 二进制 | 部署位置 | 说明 |
|---|---|---|---|
| `thick` 边缘计算网关（默认） | `edge-gateway` | 项目现场工控机 / ARM 网关（Linux） | 本地 72h SQLite 缓存、L0 安全熔断、策略与调度、Modbus / IEC 104 / OPC UA / DL/T 645 采集 |
| `thin` 轻量采集网关 | `edge-gateway-lite` | 现场轻量采集盒 | 只做协议转换 + 内存短缓存 + 上行；L0 留在 PLC / 设备侧，必须显式 `safety_owner = "plc"` |

业务上边缘网关部署在**项目现场**（养殖场 / 园区的配电间或网关柜），负责采集现场设备并本地裁决，
与云端走与模拟器相同的北向协议：上行 `POST https://ems.yunhanxx.com/ems/tsdata/ingest`（HMAC 签名，厚/薄形态报文一致），
下行 `wss://ems.yunhanxx.com/ws/ems/v1`（指令下发 + `commandAck` 回执）。现场只需把 `edge/config/default.toml` 的
`cloud.endpoint` 指向云端域名，并在 EMS「资产与采集 → 网关」登记网关、签发接入密钥（`ems_gateway_key`）。

演示环境的两个模拟器容器（`sim-farm` / `sim-pge`）**等价替代现场边缘角色**：它们直接完成「模拟设备 → 上行 →
EMS 策略判定 → 下行指令 → 回执」闭环，所以本仓库不需要、也不应在云端额外起 edge 容器。
若需演示真实 edge 采集链路，可在现场机（或服务器旁挂的 Linux 机）运行 `edge-gateway` 采集模拟器暴露的南向从站或真实设备，
上行指向云端 EMS；这属于现场侧部署，不进 `docker-compose.yml`。

## 六、回滚与排障

- **应用回滚**：Actions → `Rollback` → `app` 填 `yunhan-ems` / `yunhan-farm-sim` /
  `yunhan-pge-sim`，`tag` 留空回上一版或填历史 12 位 SHA。
- **模拟器自举失败**：多为 `EMS_FARM_PROJECT_ID` / `EMS_PGE_PROJECT_ID` 未回填或
  `EMS_SEED_USER` / `EMS_SEED_PASSWORD` 不对；核对 `.env` 后
  `IMAGE_TAG=<当前tag> docker compose up -d --force-recreate sim-farm sim-pge`。
- **导入场景报错**：先看 `bash scripts/ems-seed.sh` 输出；若 PG 未建库先单独跑
  `(set -a; . ./.env; set +a; bash scripts/ensure-ems-db.sh)`；TDengine 不可达会整体中止，
  不会留下「关系库删了、时序没删」。
- **证书 / HTTPS 自检失败**：确认 3 条 A 记录已生效；必要时 Actions 手动 Run `Setup SSL`。
- **资源水位**：`bash scripts/resource-report.sh`（新增 TDengine 768m 上限后仍应在 4C4G 预算内，
  实测常驻约 2.1G）。
