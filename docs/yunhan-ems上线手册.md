# yunhan-ems 完整部署手册

> 覆盖范围：**服务器云端部署 → 体验场景与模拟器 → 现场边缘网关 → 客户设备接入 → 验收 → 运维**。
> 读者：交付 / 实施 / 运维。按章节顺序执行即可，不需要凭记忆补步骤。
>
> 记号约定：
> - `本地 · deploy`：Windows 电脑 Git Bash，仓库 `D:\AIWorkSpace\projects\yunhan-deploy`
> - `服务器 · deploy`：`ssh -i ~/.ssh/yunhan_deploy deploy@<服务器IP>`
> - `服务器 · root`：同一台服务器以 root 登录
> - 适用前提：服务器已按 [首次上线操作手册](./首次上线操作手册.md) 初始化（bootstrap、deploy 用户、nginx、证书辅助脚本）
> - EMS 单机 docker compose 部署（客户内网、不上平台）见 EMS 仓库 `deploy/README.md`，本手册第 4 节给出差异与对照

## 0. 部署全景

EMS 有三条部署线，**不要混**：

| 形态 | 跑什么 | 部署在哪 | 用哪份部署物 |
|---|---|---|---|
| A. 云端平台（演示 / SaaS） | `ems-api` + `ems-web` + TDengine + 共享 PG/Redis；演示环境另加 `sim-farm` / `sim-pge` 两个模拟器容器 | `yunhan-deploy` 服务器（Docker Compose + GitHub Actions） | 本手册第 2–5 节 |
| B. 单机 / 客户内网 | 同上，不含模拟器容器；关系库可用 MySQL 或 PostgreSQL | 客户自备服务器 / 虚拟机 | EMS 仓库 `deploy/docker-compose.yml` + `deploy/README.md` |
| C. 现场边缘 | `edge-gateway`（thick）或 `edge-gateway-lite`（thin） | 客户项目现场（配电间 / 网关柜，Linux） | `edge/` 编译出的静态二进制 + `edge/config/default.toml` |

现场边缘与设备接入（第 6、7 节）**对 A、B 两条路线通用**：云端都不直连现场设备，现场协议（Modbus TCP / IEC 104 / OPC UA / DL/T 645）只在边缘网关终结，网关用 HTTP 上行 + WS 下行与云端通信。

```
现场设备（电表 / PLC / 传感器 / 逆变器 …）
        │ Modbus TCP / IEC 104 / OPC UA / DL/T 645（现场网段）
        ▼
现场边缘网关 edge-gateway（thick：72h 缓存 + 本地策略 + L0 裁决）
        │ 上行 POST /edge/v1/tsdata/ingest（HMAC v2）  WS /ws/ems/v1（指令 + 回执）
        ▼
公网 443 ──▶ 宿主机 nginx（TLS 终结）
              ├─ ems.yunhanxx.com      → 127.0.0.1:10085  ems-web ─/api/→ ems-api:8090
              ├─ farm-sim.yunhanxx.com → 127.0.0.1:10086  sim-farm（演示用，替代现场边缘）
              └─ pge-sim.yunhanxx.com  → 127.0.0.1:10087  sim-pge （演示用，替代现场边缘）
                                             │
                        ems-api ──▶ 共享 PostgreSQL（yunhan_ems）+ Redis(db4) + TDengine（yunhan_ems）
```

## 1. 组件、端口与域名

| 组件 | 形态 | 宿主机端口（仅 127.0.0.1） | 说明 |
|---|---|---|---|
| `ems-web` | 容器 Nginx 托管前端 + 反代 `/api/`、`/ws/` | `EMS_WEB_PORT`，默认 10085 | 对外域名 `ems.yunhanxx.com` |
| `ems-api` | 容器 | 容器内 8090，不映射宿主机 | 健康检查 `/health`，经前端为 `/api/health` |
| `tdengine` + `tdengine-init` | 容器（3.3.6.0，内存上限 768m） | `TDENGINE_REST_PORT`，默认 16041 | 一次性 init 建库建账号 `ems_tsdb_*` |
| `ems-upload-init` | 一次性容器 | — | 初始化上传卷属主 |
| 共享 PostgreSQL 17 | 共享容器 `yunhan-postgres` | 15432 | 新库 `yunhan_ems`（`EMS_DB_NAME`），98 张表 |
| 共享 Redis 7 | 共享容器 | 16379 | EMS 用 **db 4** |
| `sim-farm` / `sim-pge` | 容器（演示用） | `FARM_SIM_PORT` / `PGE_SIM_PORT`（10086 / 10087） | 共用镜像 `yunhan-ems-simulator`，靠环境变量区分场景 |

- 服务器建议：≥4 核 8G（最低 4C4G，手册记录常驻约 2.1G，上线后以 `bash scripts/resource-report.sh` 实测为准）；系统盘留足备份与日志空间。
- 数据库初始化：`scripts/ensure-ems-db.sh` 幂等建 `yunhan_ems` 库并导入 `initdb/postgres/sql/ems/` 下 3 个 PG SQL（`01_yunhan_schema.sql`、`02_quartz.sql`、`03_yunhan_ems_schema.sql`，后者含 6 条内置协议驱动种子）。
- 域名：`ems.yunhanxx.com`、`farm-sim.yunhanxx.com`、`pge-sim.yunhanxx.com` 三条 A 记录指向服务器 IP（只需正式 EMS 时可只建 `ems`）。

## 2. 部署前准备（一次性）

### 2.1 服务器与网络

1. 腾讯云安全组入站只放行：TCP 22（建议限固定 IP）、80、443。
2. DNS 添加三条 A 记录（见上）。本地 `nslookup ems.yunhanxx.com` 确认解析生效——**未生效则证书签发必失败**。
3. 服务器已按首次上线手册初始化：`/opt/yunhan-deploy` 仓库、`deploy` 用户、Docker、`/usr/local/sbin/yunhan-setup-ssl` 证书辅助脚本（未装则 `服务器 · root` 执行 `cd /opt/yunhan-deploy && bash scripts/install-ssl-helper.sh`）。

### 2.2 镜像仓库（TCR）与 GitHub Secrets

- TCR 命名空间 `yunhan` 下需有仓库：`yunhan-ems-api`、`yunhan-ems-web`、`yunhan-ems-simulator`、`tdengine`、`python`（个人版不会自动建库）。
- GitHub Secrets 已配齐 6 个：部署 SSH 2 个 + Gitee 源码拉取 2 个（`GITEE_USER` / `GITEE_TOKEN`）+ TCR 2 个（`TCR_USERNAME` / `TCR_PASSWORD`）。
- Gitee 仓库 `yunhaninfo/yunhan-ems` 与 `yunhaninfo/yunhan-ems-simulator` 可被 Actions 读取，且 `main` 分支已合入本次要部署的改动。

### 2.3 服务器 `.env`（服务器 · deploy，`/opt/yunhan-deploy/.env`，权限 600）

> ⚠ **必须在第 2 步 Deploy Global Config 之前完成**：新版 `docker-compose.yml` 的 `ems-api` 对下列三个密钥使用必填校验（`${VAR:?}`），缺变量会让 `Deploy Global Config` 的 compose 语法校验直接失败并自动回滚；`ensure-ems-db.sh` 等脚本也依赖这些变量。

```bash
cd /opt/yunhan-deploy
# 三个密钥互不相同，各生成一次（已有非空值则跳过；不回显明文）
for k in EMS_JWT_SECRET EMS_CHANNEL_SECRET EMS_KEY_WRAP_SECRET; do
  if ! grep -q "^${k}=." .env; then
    sed -i "/^${k}=/d" .env
    echo "${k}=$(openssl rand -hex 32)" >> .env
  fi
done
# 端口（可省，compose 有相同默认值；已存在则跳过）
grep -q '^EMS_WEB_PORT=' .env || echo 'EMS_WEB_PORT=10085' >> .env
grep -q '^FARM_SIM_PORT=' .env || echo 'FARM_SIM_PORT=10086' >> .env
grep -q '^PGE_SIM_PORT=' .env || echo 'PGE_SIM_PORT=10087' >> .env
grep -q '^TDENGINE_REST_PORT=' .env || echo 'TDENGINE_REST_PORT=16041' >> .env
# 确认（只显示键名与值的长度，不打印明文）
awk -F= '/^EMS_/{printf "%s len=%d\n", $1, length($2)}' .env
```

EMS 相关变量（对照 `.env.example` 核对，不要重复追加）：

| 变量 | 默认 / 建议 | 说明 |
|---|---|---|
| `EMS_JWT_SECRET` | 必填，`openssl rand -hex 32` | JWT 签名密钥 |
| `EMS_CHANNEL_SECRET` | 必填，独立随机 | 旧版全局共享通道密钥（v1 兼容用） |
| `EMS_KEY_WRAP_SECRET` | 必填，独立随机 | 加密 `ems_gateway_key.secret_sealed` 的主密钥。**丢失后已签发密钥全部无法解封，只能重新签发** |
| `EMS_DB_NAME` | `yunhan_ems` | 共享 PG 中的库名 |
| `EMS_DEPLOYMENT_MODE` | `saas`（平台）/ `private`（私有化单租户） | `private` 会自动开启单租户，仅按项目隔离 |
| `EMS_CAPTCHA_ENABLED` | 演示 `false`；**正式开放前改 `true`** | 登录验证码 |
| `EMS_CORS_ALLOWED_ORIGINS` | `https://ems.yunhanxx.com` | 换成客户实际域名 |
| `EMS_TSDB_DATABASE` / `USERNAME` / `PASSWORD` | `yunhan_ems` / `yunhan_ems` / 强口令（留空用 compose 默认 `Yunhan_ems_2026`，正式环境务必改） | TDengine 业务库与账号 |
| `EMS_FARM_PROJECT_ID` / `EMS_PGE_PROJECT_ID` | 由 `ems-seed.sh` 回填 | 模拟器对接的项目 ID |
| `SIM_WEB_USER` / `SIM_WEB_PASSWORD` | `admin` / 演示 `admin123`，**正式改强口令** | 模拟器 Web 登录账号 |
| `EMS_SEED_USER` / `EMS_SEED_PASSWORD` | 演示 `admin` / `admin123` | 模拟器自举与 `ems-seed.sh` 调后端用的账号 |
| `ENFORCE_INITIAL_PASSWORD_CHANGE` | 演示 `false`；正式 `true` | 演示需要保持 `false`（seed 脚本以 `admin/admin123` 登录） |
| `EMS_SRC_DIR` | 默认 `/opt/yunhan-deploy/state/ems-src`（一般不用写） | 体验场景脚本目录；`Deploy yunhan-ems` 自动同步 `deploy/demo` 到 `${EMS_SRC_DIR}/deploy/demo` |
| `BACKUP_PG_DBS` / `BACKUP_UPLOAD_VOLUMES` | 含 `yunhan_ems` / `yunhan-ems-upload` | 备份范围，确认已包含 |

### 2.4 体验场景脚本（无需手工检出）

`scripts/ems-seed.sh` 需要 yunhan-ems 仓库的 `deploy/demo/`。`Deploy yunhan-ems` 在构建阶段打包、部署阶段自动同步到服务器 `/opt/yunhan-deploy/state/ems-src/deploy/demo`（`deploy` 用户可写；旧文档的 `/opt/yunhan-ems-src` 位于 root 的 `/opt` 下，deploy 无法创建，已废弃）。若在 `.env` 自定义了 `EMS_SRC_DIR`，则自行把 `deploy/demo` 放到 `${EMS_SRC_DIR}/deploy/demo`。

## 3. 云端部署（GitHub Actions，按顺序）

所有部署动作在 GitHub Actions 手动触发，不直接登录服务器改文件。

### 第 1 步：Sync Base Images

把 `postgres:17-alpine`、`redis:7-alpine`、`alpine:3.20`、`tdengine/tdengine:3.3.6.0`、`python:3.13-slim` 同步到 TCR（入参留空用默认列表）。

- 推送前确认 TCR 命名空间 `yunhan` 下已创建仓库：`postgres`、`redis`、`alpine`、`tdengine`、`python`（基础镜像），以及 `yunhan-ems-api`、`yunhan-ems-web`、`yunhan-ems-simulator`（EMS 首次构建推送前创建；个人版 TCR 不会自动建库，推送报 `name unknown` / 404 即缺仓库）。
- 已执行过基础镜像同步的服务器，只需补跑一次把 `tdengine/tdengine:3.3.6.0` 与 `python:3.13-slim` 推到 TCR。

### 第 2 步：Deploy Global Config

同步 `apps.conf` / `docker-compose.yml` / `nginx/` / `scripts/` / `initdb/` / `.env.example`，并校验 compose 语法、`nginx -t`、已部署应用自检。失败会自动恢复全局文件；按日志补 `.env` 或基础镜像后重跑。

### 第 3 步：Deploy yunhan-ems

`Actions → Deploy yunhan-ems → Run workflow`（`ref` 默认 `main`，可填 `test/dev/commit`）。流程：构建 `yunhan-ems-api` / `yunhan-ems-web` → 推 TCR → 跑 `scripts/ensure-ems-db.sh`（**新库**建库并导入 3 个 PG SQL）→ `deploy.sh` 启动 `ems-api` / `ems-web`（依赖 `tdengine-init`、`ems-upload-init` 成功）→ 建/补证书 + nginx 站点 → 健康自检与 HTTPS 自检；失败自动回滚容器。

验证：

```bash
# 本地 · deploy
curl -fsS https://ems.yunhanxx.com/api/health
# 浏览器打开 https://ems.yunhanxx.com，演示账号 admin / admin123
```

> ⚠ 若该服务器**以前部署过 EMS**（`yunhan_ems` 库已含 `ems_project` 表），`ensure-ems-db.sh` 会跳过导入，`03_yunhan_ems_schema.sql` 里后加的种子（如 6 条内置协议驱动）**不会自动进库**。处理办法见第 9 节「旧库补种子」。

### 第 4 步：导入两个体验场景（`EMS 场景导入` workflow）

**做什么**：把养殖场（`DEMO-FARM`）与光储充园区（`DEMO-PV-ESS-EV`）两个体验场景写进共享 PG（`yunhan_ems`）和 TDengine，并把生成的项目 ID 回填到服务器 `.env`，供第 5 步的模拟器对接。

**前置（缺一不可，按顺序确认）**：

1. 第 3 步 **Deploy yunhan-ems** 已成功（服务器存在 `state/yunhan-ems.current`，且 `yunhan-ems-api` / `yunhan-ems-tdengine` 为 healthy）。
2. **Deploy yunhan-ems** 已把场景脚本同步到服务器 `/opt/yunhan-deploy/state/ems-src/deploy/demo/`（`demo.py`、`scenarios.py`）。
3. **Sync Base Images** 已把 `python:3.13-slim` 同步到 TCR（脚本要起一次性 python 容器）。
4. 服务器 `.env` 已填 `EMS_JWT_SECRET / EMS_CHANNEL_SECRET / EMS_KEY_WRAP_SECRET`（2.3 节），且 EMS 仍是初始账号 `admin / admin123`、`ENFORCE_INITIAL_PASSWORD_CHANGE=false`（脚本用 `admin / admin123` 登录后端做能耗重算；即使登录失败，场景数据仍会创建，只是跳过重算并打印提示）。

**怎么执行（不需要填任何参数）**：

GitHub → **Actions** → 左侧 **`EMS 场景导入`** → 右上 **Run workflow** → 分支保持 `main` → 点绿色 **Run workflow**。

- 该 workflow **没有输入项**，点开直接运行即可。
- 耗时约 3–10 分钟（拉 python 镜像、安装 `psycopg2`、生成 45 天历史时序、调用两次后端重算）；期间与部署脚本共用服务器锁，若恰好在部署其他应用会排队等待。

**脚本具体做三件事**（服务器 `deploy` 用户执行 `bash scripts/ems-seed.sh`）：

1. 起一次性 python 容器（挂载 `state/ems-src/deploy/demo`，连 `postgres:5432/yunhan_ems` 与 `http://tdengine:6041`），先后执行：
   `demo.py create --scenario farm-energy` 与 `demo.py create --scenario pv-ess-ev-park`
   （各建项目/拓扑/设备/测点/策略/工单/产量种子 + 45 天 15 分钟粒度历史时序，并调后端 `/ems/energy/recalc` 生成小时/日能耗）。
2. 按 `project_code` 读回 `DEMO-FARM` / `DEMO-PV-ESS-EV` 的 `project_id`，写回服务器 `.env` 的 `EMS_FARM_PROJECT_ID` / `EMS_PGE_PROJECT_ID`。
3. 若 `yunhan-farm-sim` / `yunhan-pge-sim` 容器已存在，用原镜像 tag 重启它们以加载新 `project_id`；**尚未部署时跳过重启**（第 5 步启动时会直接读取新的 `project_id`）。

**怎么判断成功（Actions 日志 `导入体验场景` job 里找这些行）**：

```text
[ems-seed] 导入养殖场 + 光储充场景 ...
  已创建 [101] DEMO-FARM  设备 13 台，时序 4 万余行，产量 ... 行，工单 ... 单，重算 OK code=200
  已创建 [102] DEMO-PV-ESS-EV  设备 10 台，时序 ... 行，... 重算 OK code=200
[ems-seed] DEMO-FARM=101  DEMO-PV-ESS-EV=102
[ems-seed] 模拟器尚未部署，跳过重启（随后运行 Deploy EMS Simulators 会直接用新 project_id 启动）
[ems-seed] 完成
```

- 企微群会收到 `✅ EMS 场景导入成功：yunhan-ems`。
- 验证：打开 `https://ems.yunhanxx.com`（`admin / admin123`）→ 项目选择器里依次出现「云瀚智慧养殖场」「云瀚光储充一体化零碳园区」（养殖场 13 台设备、光储充 10 台设备）；首次尚未部署模拟器时实时数据为空属正常，模拟器上线后开始刷新。
- 可选只读核对（服务器 · deploy）：
  ```bash
  docker exec yunhan-postgres psql -U yunhan -d yunhan_ems -c \
    "select project_id, project_code, project_name from ems_project where project_code like 'DEMO-%' order by project_id"
  grep -E '^EMS_(FARM|PGE)_PROJECT_ID=' /opt/yunhan-deploy/.env
  ```

**失败排查**：

| 日志 / 现象 | 原因 | 处理 |
|---|---|---|
| `EMS 尚未部署成功（无 state/yunhan-ems.current）` | 第 3 步未做或失败 | 先跑 **Deploy yunhan-ems** |
| `服务器缺少 scripts/ems-seed.sh` | 服务器脚本未同步 | 先跑 **Deploy Global Config** |
| `缺少 /opt/yunhan-deploy/state/ems-src/deploy/demo/demo.py` | 场景脚本未同步 | 重跑 **Deploy yunhan-ems** |
| 拉取 `python:3.13-slim` 失败 / `pull access denied` | TCR 无该镜像 | 跑 **Sync Base Images**，并确认 TCR 有 `python` 仓库 |
| `无法连接数据库` / `... 无 ems_project` | `yunhan_ems` 库或表未建好 | 重跑 **Deploy yunhan-ems**（`ensure-ems-db.sh` 幂等导表） |
| `project_code 全局唯一，请换一套编码` | `DEMO-FARM` 等编码已被其他租户占用 | 清理占用租户的同名演示项目（`demo.py delete --yes`）后重导 |
| `! 登录后端失败（跳过后端重算）` | admin 密码不是 `admin123` 或开启了强制改密 | 演示环境保持 `admin / admin123` + `ENFORCE_INITIAL_PASSWORD_CHANGE=false`，改回后重跑本步补齐小时/日能耗 |
| 任务超时或网络中断 | 首次拉镜像/重算较慢 | 直接重跑本步即可（幂等） |

**重复执行与更新场景**：

- 可反复执行：`demo.py create` 对同场景**先删后建**，不会产生重复项目，但 `project_id` 会变；脚本自动回写 `.env` 并在模拟器已部署时重启容器，无需人工干预。
- 场景定义来自 `Deploy yunhan-ems` 同步的最新 `deploy/demo`（`/opt/yunhan-deploy/state/ems-src/deploy/demo`）。若改了场景（项目显示名、新增设备/测点），先重跑 **Deploy yunhan-ems** 同步脚本，再跑 **EMS 场景导入**；不需要登录服务器 `git pull`。
- 若服务器 `.env` 自定义了 `EMS_SRC_DIR`，需自行保证 `${EMS_SRC_DIR}/deploy/demo/demo.py` 存在（默认不需要改）。

### 第 5 步：Deploy EMS Simulators

> 前置：`farm-sim.yunhanxx.com` 与 `pge-sim.yunhanxx.com` 的 A 记录已解析到服务器（`nslookup farm-sim.yunhanxx.com` 返回本机 IP）。域名未解析会导致首次证书签发失败，部署直接报错回滚（不会留下半启动容器）。

`Actions → Deploy EMS Simulators → Run workflow`（`ref` 默认 `main`）。构建 `yunhan-ems-simulator` 镜像并部署 `yunhan-farm-sim`、`yunhan-pge-sim` 两个容器，`--auto-connect` 走内网 `http://ems-web:80/api` 自举：登录 EMS → 建网关 → 签发网关密钥 → 连 WS 下行 → 周期上行。

> `SIM_EMS` 必须带 `/api` 后缀：ems-web 容器里的 nginx 只把 `/api/`、`/prod-api/`、`/ws/` 反代给 `ems-api:8090` 并剥掉前缀，其余路径全交给前端静态资源（SPA fallback）。模拟器上行客户端对 endpoint 原样拼接，不会自动补 `/api`。

验证：打开 `https://farm-sim.yunhanxx.com` 与 `https://pge-sim.yunhanxx.com`（`admin / admin123`，以 `SIM_WEB_PASSWORD` 为准），确认设备清单、上行上报、最近下行指令有记录；EMS 对应项目下能看到设备与实时数据。

首次部署常见报错：

| 日志现象 | 原因 | 处理 |
|---|---|---|
| `DNS problem: NXDOMAIN looking up A for farm-sim…`，随后 `cannot load certificate`、`nginx -t 失败` | 该子域名没有 A 记录；证书签发失败后脚本已自动撤销站点链接 | DNS 添加 `farm-sim` / `pge-sim` 两条 A 记录指向服务器公网 IP，`nslookup` 确认后重跑本 workflow（无需先跑 Setup SSL） |
| 模拟器控制台顶部 `SSE 订阅失败 / 台账自举失败：登录失败，HTTP 405 Method Not Allowed … nginx` | compose 里 `SIM_EMS` 少了 `/api` 后缀（写成 `http://ems-web:80`），`POST /login` 命中 ems-web 的 SPA 静态 location，nginx 对 POST 回 405 | `Deploy Global Config` 同步最新 compose（`SIM_EMS=http://ems-web:80/api`）后，`IMAGE_TAG=<当前tag> docker compose up -d --force-recreate sim-farm sim-pge`，或重跑 `Deploy EMS Simulators` |
| `failed to resolve reference …/yunhan-ems-api:<模拟器tag>: not found`（`compose-up` 失败） | 旧版 compose 里 `sim-farm`/`sim-pge` 声明了 `depends_on: ems-web`，compose 会拿模拟器的 tag 去拉 EMS 镜像（两者 tag 不同） | 先跑 `Deploy Global Config` 同步 compose（已移除该依赖，改为由部署顺序 + 同网络 `ems-web` 解析保证），再重跑本 workflow |

### 手工部署 / 回滚备选

```bash
# 服务器 · deploy：手工重新部署某个应用（一般只在上线排障时用）
cd /opt/yunhan-deploy && bash scripts/deploy.sh yunhan-ems <12位commit>
# 模拟器只需重建容器时
IMAGE_TAG=<当前tag> docker compose up -d --force-recreate sim-farm sim-pge
# 只读自检（可单独跑）
bash scripts/selfcheck.sh yunhan-ems
```

## 4. 路线 B：客户内网单机部署（不使用 yunhan-deploy 平台）

适用：客户没有平台服务器 / 只交付 EMS 一个系统 / 私有化内网。部署入口在 EMS 仓库 `deploy/`（`README.md` 有完整的环境变量、MySQL/PG 切换、备份恢复、HTTPS 说明）：

```bash
cd yunhan-ems/deploy
cp .env.example .env      # 按 README 改数据库/Redis 口令、管理员初始口令、JWT/通道/封装密钥
docker compose up -d      # 默认 MySQL 8.4；切 PostgreSQL 见 README「四、切换到 PostgreSQL」
```

- 初始化 SQL 在镜像首次启动时由 `deploy/initdb/` 导入（MySQL 版与 PG 版种子一致，含 6 条内置协议驱动）。
- 单机部署下 `EMS_DEPLOYMENT_MODE` 建议 `private`（隐藏租户，仅项目隔离）。
- 管理员初始口令来自 `.env`（`TENANT_ADMIN_INITIAL_PASSWORD` / `PLATFORM_ADMIN_INITIAL_PASSWORD`，以 `.env.example` 为准），首次登录按提示改密。
- 单机部署**不带模拟器**；要演示设备数据，可另起 `ems-sim`（见第 5 节）或接入真实网关（第 6、7 节）。
- 前端入口、端口、Nginx 规则、常见问题排查均以 `deploy/README.md` 为准（如默认访问 8090）。

## 5. 演示环境：模拟器的运行方式与常用操作

- 两套场景：`demo_farm_energy.yaml`（养殖场，13 设备 / 54 测点）与 `demo_pv_ess_ev_park.yaml`（光储充园区，10 设备 / 48 测点）。拓扑为多级（场区 / 栋舍 / 区域）。
- 场景导入后在 EMS 项目选择器里的显示名与顺序：第一个 **云瀚智慧养殖场**（`DEMO-FARM`，登录后默认项目）、第二个 **云瀚光储充一体化零碳园区**（`DEMO-PV-ESS-EV`）。项目清单按 `project_id` 升序返回，`ems-seed.sh` 先建养殖场再建光储充，因此默认项目即养殖场。
- 模拟器命令行关键参数（容器由 `entrypoint.sh` 拼接）：`--ems <EMS地址>`、`--username/--password`（自举用）、`--tenant-id`、`--project-id`、`--gateway-device-id`、`--scenario`、`--auto-connect`、`--speed`、`--watch-sse`；上行传输可选 `--uplink-transport http|mqtt`、`--auth-mode jwt|gateway-hmac`。
- 服务器上以环境变量区分两实例：`SIM_SCENARIO`、`SIM_GATEWAY_ID`、`SIM_PROJECT_ID`、`SIM_WEB_USER`、`SIM_WEB_PASSWORD`（见 `docker-compose.yml` 的 `sim-farm` / `sim-pge`）。
- 模拟器 Web「新增模拟设备」会调用云端接口自动在 EMS 建同编号设备与测点，但**只存在于内存，容器重启即丢**；要持久新增设备，改 `yunhan-ems-simulator` 仓库的场景 YAML 并重跑部署（见该仓 `docs/15-real-scenarios.md`）。
- 模拟器容器等价替代「现场边缘」角色，云端不需要、也不应该起 `edge` 容器（第 6 节）。

## 6. 现场边缘网关部署（真实项目）

### 6.1 形态选型

| 形态 | 二进制（`edge/` 独立 Cargo workspace） | 适用与要求 |
|---|---|---|
| `thick`（默认） | `edge-gateway` | 本地 72h SQLite 缓存、L0 安全裁决、本地策略与调度、现场协议采集；断网可续传 |
| `thin` | `edge-gateway-lite` | 只做协议转换 + 内存短缓存 + 上行 + 指令透传；**必须配置 `deployment.safety_owner = "plc"`**，否则拒绝启动；运行前要求 `deployment.profile = "thin"` |

两形态上行报文一致，云端按 `ems_gateway.edge_profile` 决定是否补做数据治理。

### 6.2 硬件与系统

- **仅 Linux**（不支持 Windows 工控机）。交付物是静态 musl 二进制（`x86_64-unknown-linux-musl` / `aarch64-unknown-linux-musl`）或容器镜像。
- 推荐设备：工规 ARM64 无风扇盒子，4 核、≥4GB 内存、≥32GB eMMC、2×RJ45、2×RS485（DL/T 645 必须）、9~36V DC、-40~85℃、看门狗；系统 Ubuntu 22.04 LTS / 麒麟 V10 / 统信 UOS。已有现场 Linux 工控机（x86_64）亦可。
- 软件依赖：无（静态二进制）；运行时只需 systemd 或容器运行时。
- 单网关测点上限 2000（`collect.max_points`）。
- 部署位置：项目现场配电间 / 网关柜，直接连现场设备网段。**云端 `yunhan-deploy` 不部署 edge 容器**。

### 6.3 安装与配置

```bash
# 编译（在 yunhan-ems/edge 目录；需 rust 工具链，见根 rust-toolchain.toml）
cargo build --release --target aarch64-unknown-linux-musl -p edge-gateway --bin edge-gateway
# thin 形态用 --bin edge-gateway-lite（或同时编译两个 bin）
```

1. 安装到网关机，例如 `/opt/yunhan-edge/edge-gateway`，配置目录 `config/`（含 `default.toml`、场景覆盖 `{env}.toml`，`EDGE_ENV` 默认 `dev`，`EDGE_CONFIG_DIR` 默认 `config`，相对工作目录）。
2. **在 EMS 先登记网关并签发密钥**（第 7 节 7.2 第 2–3 步），把 `device_id` 与发出的 `key_id` / 明文密钥填进配置。
3. 关键配置项（`edge/config/default.toml`）：

```toml
[deployment]
profile = "thick"            # thick / thin；thin 必须另设 safety_owner = "plc"

[device]
device_id = "LC-EGW-XXXXXX"  # 必须等于 EMS 网关台账 device_id

[cloud]
endpoint = "https://ems.yunhanxx.com"
tenant_id = 1
project_id = <EMS 项目ID>      # 必须与网关登记的项目一致
channel_enabled = true
# 二选一：设备级密钥（推荐）
# 用环境变量 EDGE_CLOUD__KEY_ID / EDGE_CLOUD__DEVICE_SECRET 注入，不要把明文写进仓库
# 或：mTLS 客户端证书（见下）
```

环境变量覆盖（`EDGE_` 前缀 + 层级用 `__`）：`EDGE_CLOUD__KEY_ID`、`EDGE_CLOUD__DEVICE_SECRET`、`EDGE_CLOUD__CHANNEL_ENABLED=true`、`EDGE_DEVICE__DEVICE_ID` 等；另有容器扁平变量 `CLOUD_ENDPOINT`、`TENANT_ID`、`PROJECT_ID`、`DEVICE_ID`、`MAC_ADDRESS`、`CHANNEL_SECRET`（注意扁平变量**不含** `KEY_ID` / `DEVICE_SECRET`，走 EDGE_ 前缀那组）。

mTLS 可选：`[cloud] mtls_enabled = true`，`client_cert_path` / `client_key_path` / `ca_cert_path` 成对配置；证书在 EMS 网关「证书」中登记（CN 必须等于 `X-Gateway-Id`，私钥永不上云）。

4. systemd 托管示例（`/etc/systemd/system/yunhan-edge.service`）：

```ini
[Unit]
Description=Yunhan EMS Edge Gateway
After=network-online.target
Wants=network-online.target

[Service]
User=yunhan
WorkingDirectory=/opt/yunhan-edge
Environment=EDGE_CONFIG_DIR=/opt/yunhan-edge/config
Environment=EDGE_CLOUD__KEY_ID=<key_code>
Environment=EDGE_CLOUD__DEVICE_SECRET=<明文密钥>
ExecStart=/opt/yunhan-edge/edge-gateway
Restart=always
RestartSec=5
# 程序只处理 SIGINT，systemd 默认发 SIGTERM 会直接终止进程；显式声明走优雅退出
KillSignal=SIGINT

[Install]
WantedBy=multi-user.target
```

（程序只处理 SIGINT 退出，无 HTTP 健康端点；用 `systemctl status` / 进程 + 云端在线状态判断存活。）

5. 启动后先自检身份（返回身份、密钥作用域、项目、服务端时间）：

```bash
# 在网关机上：用当前密钥按 v2 规则签名后请求
GET https://ems.yunhanxx.com/edge/v1/identity
X-Gateway-Id / X-Key-Id / X-Timestamp / X-Nonce / X-Gateway-Sign
```

网关会拉 `/ems/gateways/config`（点位表 / 驱动 / 采集周期）与 `/ems/gateways/strategy/snapshot`（策略快照），按云端的 `ems_gateway.edge_profile` 与台账运行。

### 6.4 容器方式（可选）

当前仓库**没有 Dockerfile / 镜像流水线**；docker 化需要自行构建多架构镜像（`buildx` amd64+arm64，运行镜像用 distroless/alpine）。必须注意：

| 项 | 要求 |
|---|---|
| 网络 | `network_mode: host`（或 macvlan），否则采不到现场设备网段 |
| 串口 | DL/T 645 需 `--device=/dev/ttyS0`（或 compose `devices:`） |
| 卷 | `/var/lib/edge`（SQLite 缓存）、`/etc/edge/strategy`、`/etc/edge/upgrade`、`/etc/edge/certs` 必须挂卷 |
| 停止信号 | 必须写 `STOPSIGNAL SIGINT`，否则 `docker stop` 等 10s 后 SIGKILL |
| 健康检查 | 无 HTTP 端点，只能用进程/状态文件探测 |
| 硬件看门狗 | 需 `--device=/dev/watchdog` 或宿主机承担 |

正式交付优先「工规网关 + systemd 二进制」；客户已有容器平台时再选镜像方式。

## 7. 客户设备接入（设备怎么进 EMS）

### 7.1 接入模型（先明确三件事）

1. **云端不直连现场设备**：Modbus / IEC 104 / OPC UA / DL 645 只在现场边缘网关监听；设备要么挂在网关下（RS485 / 现场网口），要么自带通信模组当「单设备网关」。
2. **任何数据源在 EMS 里都必须有一条 `ems_gateway` 记录**（真实网关、单设备网关、模拟器都算），并持有该网关的接入密钥。
3. **设备（`ems_device`）通过 `gateway_id` 归属到网关**；设备本身不存密钥（RS485 下挂设备的信任边界在网关）。

### 7.2 标准接入流程（真实项目，按顺序）

| 步 | 在哪做 | 填什么 | 落库 / 接口 |
|---|---|---|---|
| 1 | EMS「资产与采集 → 拓扑」 | 先建拓扑（多场区 → 栋舍 → 区域，可多级） | `ems_topology_node` |
| 2 | 「资产与采集 → 网关」→ 新增网关 | **设备标识** `deviceId`（`LC-EGW-{MAC后6位}`，与网关配置 `device.device_id` 必须一致）、名称、安装位置、部署形态 `thick/thin`、离线缓存小时 | `ems_gateway` |
| 3 | 网关列表行内「密钥」→ 签发密钥 | 作用域选「网关级」或「设备级」（设备级必须选本网关下设备）；有效期天数；备注。**明文密钥只在弹窗显示一次**，立即写入网关 `EDGE_CLOUD__KEY_ID` / `EDGE_CLOUD__DEVICE_SECRET` | `POST /ems/gateways/{id}/keys` → `ems_gateway_key` |
| 4 | 网关本机配置并启动 | 第 6.3 节配置；先 `GET /edge/v1/identity` 自检 | — |
| 5 | EMS「设备台账」→ 新增设备 | 设备编号 `deviceCode`（项目内唯一）、名称、类型、拓扑节点、**所属网关**、通信协议（下拉：6 类协议码，可手输旧值） | `ems_device` |
| 6 | 设备详情 → 测点 → 新增 | 测点编码、数据类型、单位、采集周期，**启用绑定**：驱动编码（下拉：内置 6 驱动 + 租户自建）、协议地址（如 `40001` / `HR:100`，按驱动格式）、绑定数据类型、读写权限、倍率、偏移 | `ems_point.binding` |
| 7 | 网关侧确认 | 网关拉 `/ems/gateways/config` 拿到点位表并开始轮询；EMS 设备在线、实时数据出现 | — |

> 注意两个名字别填混：**网关的 `deviceId`**（`ems_gateway.device_id`）与**设备的 `deviceCode`**（`ems_device.device_code`）是两套标识。
> 设备不选网关也能保存（`ems_device.gateway_id` 可空），但不会有采集数据——交付清单应写死「设备必须绑网关」。
> 设备级密钥只能写它绑定设备的测点（上行校验 `ensure_device_scope`）；设备必须属于密钥所属网关才能签发（`ensure_device_under_gateway`）。

### 7.3 协议与驱动

- 设备「通信协议」可选 `modbus / opcua / iec104 / dl645 / mqtt / sunspec`（来自 `GET /ems/protocol-drivers/kinds`）。
- 测点「驱动编码」来自 `ems_protocol_driver`：6 个平台内置驱动（`modbus-tcp`、`iec104`、`opcua`、`dl645`、`mqtt`、`sunspec`，`tenant_id=0`，只读，含 `capabilities` 与 `config_schema`）+ 租户自建驱动（`POST/PUT/DELETE /ems/protocol-drivers`，编码与协议类型创建后不可改，唯一索引含软删行）。
- 能力如实标注：`dl645`、`sunspec` 只读（`write=false`）；`opcua` 支持读/写/订阅/浏览；`modbus-tcp` 读/写；`iec104` 读/写/订阅。
- 命名差异：设备 `protocol` 用 `modbus` 等短码，测点驱动编码用 `modbus-tcp`，演示场景里还有 `modbus_tcp` / `bacnet_ip` 等历史写法——只影响展示，按界面下拉选即可。

### 7.4 设备「直连」场景的处理

| 设备能力 | 做法 |
|---|---|
| 设备自带 4G/以太网，可发 HTTP | 在 EMS 把它登记为**单设备网关**（`deviceId` 用设备序列号，如 `DTU-<SN>`），把该设备 `gateway_id` 指向它，签发**设备级密钥**（scope=device）；固件按 v2 规则签名 `POST /edge/v1/tsdata/ingest`。密钥只能写该设备测点 |
| 设备可发 MQTT | 走 MQTT 上行（`ems.mqtt.enabled=true`，主题 `{prefix}/{projectId}/tsdata/ingest`）。**无独立签名**，安全完全依赖 Broker 账号 + ACL 按项目隔离主题；默认关闭，不作为默认交付 |
| 设备只有 RS485 / Modbus 等现场口 | 只能经现场边缘网关采集，设备本身无密钥 |
| 想「设备不经任何登记直接传到云」 | **不支持**。云端没有现场协议监听，也没有匿名/免登记通道 |

### 7.5 三类凭据与安全机制（已实现）

| 凭据 | 用法 | 说明 |
|---|---|---|
| 设备级密钥（推荐） | `X-Gateway-Id` + `X-Key-Id` + `X-Timestamp` + `X-Nonce` + `X-Gateway-Sign`，签名串 `edge:v2:{gateway}:{key_id}:{ts}:{nonce}`（hex HMAC-SHA256） | 上行 `/edge/v1/**`、`/ems/tsdata/ingest`、配置/策略拉取、WS 下行 `/ws/ems/v1` 均支持；可按网关单独吊销 |
| mTLS 客户端证书 | 证书 CN 必须等于 `X-Gateway-Id`，指纹在台账、有效期内 | 在 EMS 网关「证书」登记/轮换/吊销；私钥永不上云；被吊销后握手立即拒绝 |
| 全局共享密钥（v1 兼容） | 无 `X-Key-Id`，签名串 `{gateway}:{ts}` | 仅兼容存量网关；`ems.gateway_allow_legacy_secret=false` 可整体关闭（生产建议关） |

- 防重放：`X-Timestamp` 时间窗默认 ±300s（超窗返回 `GatewayClockSkew`，提示校时）；`X-Nonce` 服务端去重。WS 下行同样带 `key_id` + `nonce`。
- 隔离防篡改：租户 / 项目 / 设备范围由**服务端按网关台账回写**，客户端自报只做一致性校验。
- 密钥存储：`ems_gateway_key.secret_sealed` 为 AES-256-GCM 密文（主密钥 `EMS_KEY_WRAP_SECRET`），库里只留末 4 位 `secret_hint`；接口与日志均不输出明文；明文只在签发/轮换响应中出现一次。
- 生命周期：「网关 → 密钥」支持 签发 → 轮换（旧钥进入宽限期，默认 24h）→ 吊销（立即失效）；可设有效期（到期前 30 天标「即将到期」）。
- 权限：密钥/网关/设备写操作挂 `ems:asset:edit`，读挂 `ems:asset:list`。

### 7.6 常见接入失败对照

| 现象 / 报错 | 原因 | 处理 |
|---|---|---|
| `401` 缺签名头 / 凭据无效 | 密钥与网关不匹配、`X-Key-Id` 填错、密钥已吊销/过期、`deviceId` 与台账不一致 | 核对 `device_id`、`key_id`、密钥明文；必要时轮换重签 |
| `GatewayClockSkew`（时间戳超窗） | 网关机时钟偏差 >300s | 开 NTP，校准系统时间 |
| 设备级密钥报「设备不属于网关」 | 签发时选的设备没绑到该网关，或选错设备 | 先把设备 `gateway_id` 改到该网关，再签发 |
| 网关已上报但设备无数据 | 设备未绑网关 / 设备 `protocol`、测点 `binding` 与网关配置不一致 / 点位未在网关配置 | 按 7.2 第 5–7 步补齐；网关拉取 `/ems/gateways/config` |
| 返回 `401002 项目未启用该业务模块：…` | 项目 `enabled_modules` 白名单不含该模块（P2 功能开通边界） | 项目设置中补该模块或置空（空=全量）；详见 `docs/menu-architecture.md` 第 6 节 |
| 上行 `401` 但签名正确 | 后端 `ems.channel_secret` / `KEY_WRAP_SECRET` 配错或主密钥被换过（解封失败） | 检查服务端密钥；主密钥变更需重新签发全部网关密钥 |

### 7.7 旧库补种子（协议驱动）

全新库导入 `03_yunhan_ems_schema.sql` 会自动带 6 条 `ems_protocol_driver` 内置行；**已存在的库**不会补。处理：

```bash
# 服务器 · deploy：从仓库快照里取出 ems_protocol_driver 的 insert 语句执行（或用 psql -f 手工导那几行）
grep -n "insert into ems_protocol_driver" -A 8 /opt/yunhan-deploy/initdb/postgres/sql/ems/03_yunhan_ems_schema.sql | head -20
```

随后用 `admin` 登录 EMS，打开任一设备详情 → 测点，驱动编码下拉应出现 6 项。

## 8. 验收清单（交付前逐项打勾）

| # | 检查项 | 方法 | 通过标准 |
|---|---|---|---|
| 1 | 云端平台健康 | `curl -fsS https://ems.yunhanxx.com/api/health`；`bash scripts/selfcheck.sh yunhan-ems` | 200；自检退出码 0 |
| 2 | 三个应用部署成功 | `docker ps`（`yunhan-ems-api`、`yunhan-ems-web`、`yunhan-tdengine`、`yunhan-farm-sim`、`yunhan-pge-sim` healthy） | 全部 healthy |
| 3 | 演示场景导入 | Actions **EMS 场景导入** 成功（或服务器 `bash scripts/ems-seed.sh` 输出 `DEMO-FARM=… DEMO-PV-ESS-EV=…`）；EMS 项目列表依次为「云瀚智慧养殖场」「云瀚光储充一体化零碳园区」 | 两项目可切换，默认进入养殖场 |
| 4 | 设备台账齐全 | EMS 养殖场项目设备 13 台 / 光储充 10 台 | 与场景一致 |
| 5 | 实时数据上报 | EMS 实时监控/驾驶舱：养殖场 54 测点、光储充 48 测点有值且在更新 | 测点覆盖完整、数值在刷新 |
| 6 | 策略与指令闭环 | 模拟器 Web 注入超阈值（如舍温 35℃/氨气 25ppm），等策略周期（约 60s） | EMS 控制任务 `success`，模拟器「最近下行指令」有回执 `commandAck success` |
| 7 | 模块边界（P2） | 将某项目 `enabled_modules` 临时设为不含某模块，调该模块接口 | 返回 `401002`；恢复/置空后 200 |
| 8 | 协议驱动 | 设备表单「通信协议」下拉 6 项；测点「驱动编码」下拉 6 项（+自建） | 可选中、可保存 |
| 9 | 网关密钥 | 「网关 → 密钥」签发一把 → 轮换 → 吊销 | 明文只出现一次；吊销后旧钥立即被拒 |
| 10 | 边缘接入（有现场网关时） | 网关 `GET /edge/v1/identity` 返回身份与项目；EMS 网关心跳/在线状态 | 身份正确、在线 |
| 11 | 资源水位 | `bash scripts/resource-report.sh` | 内存/磁盘在预算内（4C4G 参考：常驻约 2.1G） |
| 12 | 备份 | 触发 `Backup` workflow 或 `bash scripts/backup.sh`，检查 `/var/backups/yunhan` | 含 `yunhan_ems` PG 导出与 `yunhan-ems-upload`；**不含 TDengine** |
| 13 | 正式化安全（仅生产） | 见 9.4 | 改密、开验证码、强制改密、关闭共享密钥 |

## 9. 运维

### 9.1 日志与排障

```bash
# 服务器 · deploy
cd /opt/yunhan-deploy
docker logs --tail 200 yunhan-ems-api
docker logs --tail 100 yunhan-farm-sim
bash scripts/selfcheck.sh yunhan-ems          # 只读自检：tag/容器/健康/HTTPS
bash scripts/resource-report.sh               # CPU / 内存 / 磁盘 / 容器占用
```

- **证书 / HTTPS 失败**：确认 DNS 已解析到服务器；必要时 `Actions → Setup SSL`；或 `服务器 · root` 执行 `cd /opt/yunhan-deploy && bash scripts/setup-ssl.sh --all`（改了 `scripts/setup-ssl.sh` 需重跑 `install-ssl-helper.sh`）。
- **模拟器自举失败**：多为 `EMS_FARM_PROJECT_ID` / `EMS_PGE_PROJECT_ID` 未回填，或 `EMS_SEED_USER` / `EMS_SEED_PASSWORD` 不对；核对 `.env` 后 `IMAGE_TAG=<当前tag> docker compose up -d --force-recreate sim-farm sim-pge`。
- **导入场景报错**：先看 `ems-seed.sh` 输出；若 PG 未建库先跑 `(set -a; . ./.env; set +a; bash scripts/ensure-ems-db.sh)`；TDengine 不可达会整体中止（不会留下「关系库删了、时序没删」）。
- **后端慢 SQL 日志**：dev 环境慢查询阈值打印 `WARN summary="SELECT …"` 属正常提示，不是错误。

### 9.2 备份与恢复

- 备份范围（`scripts/backup.sh`，由 `Backup` workflow 定时/手动）：PostgreSQL 各库（含 `yunhan_ems`）`pg_dump -Fc`、Redis RDB、上传卷 tar.gz、`.env`；保留 `BACKUP_KEEP_DAYS` 天；落在 `/var/backups/yunhan`，**未接异地/对象存储**。
- ⚠ **TDengine 时序数据不在备份范围**，演示环境可接受；生产需要另行备份（或明确告知客户重建历史代价）。
- 应用回滚：`Actions → Rollback`，`app` 填 `yunhan-ems` / `yunhan-farm-sim` / `yunhan-pge-sim`，`tag` 留空回上一版或填历史 12 位 SHA（`deploy.sh` 若健康自检失败也会自动回滚容器）。

### 9.3 升级与变更

1. 代码合入 `main`（`yunhan-ems` / `yunhan-ems-simulator` / `yunhan-deploy`）。
2. 若改了结构/种子：确认 MySQL 与 PG 两版 `03_yunhan_ems_schema.sql` 同步，并把 PG 版同步到 `yunhan-deploy/initdb/postgres/sql/ems/`（首次建库用）。
3. Actions：`Deploy Global Config`（改了 nginx/compose/scripts/initdb 时）→ `Deploy yunhan-ems`（或 `Deploy EMS Simulators`）。
4. 升级后跑第 8 节验收关键项。

### 9.4 正式开放前的安全清单

| 项 | 演示默认 | 正式要求 |
|---|---|---|
| 管理员口令 | `admin / admin123` | 全部改强口令；`ENFORCE_INITIAL_PASSWORD_CHANGE=true` |
| 登录验证码 | `EMS_CAPTCHA_ENABLED=false` | `true` |
| 模拟器 Web 口令 | `admin123` | 改 `SIM_WEB_PASSWORD`（或不对外暴露模拟器） |
| 旧版共享通道密钥 | 允许（v1 兼容） | 全部网关改设备级密钥后，服务端关闭 `gateway_allow_legacy_secret` |
| 安全组 | 22 对 0.0.0.0 | 22 限固定 IP；80/443 按需 |
| 租户隔离 | `EMS_DEPLOYMENT_MODE=saas` | 私有化部署设 `private` 并理解「仅项目隔离」 |
| 备份 | 仅本机 | 至少加一份异地/对象存储 |

> ⚠️ `EMS_CAPTCHA_ENABLED=true` 同时会影响 `sim-farm` / `sim-pge`：模拟器的 `--auto-connect` 用服务账号登录 EMS 时**不携带验证码**（`sim-uplink` 的 `login()` 固定 `code: null`），验证码一开，模拟器会卡在「登录失败：验证码错误」。模拟器是演示用组件，正式环境通常不再部署；若要保留，须保持验证码关闭或改为不自动登录。

## 10. 附录

### A. 关键路径速查

| 位置 | 说明 |
|---|---|
| `yunhan-deploy/docker-compose.yml` | EMS / TDengine / 模拟器服务定义与端口、卷、健康检查 |
| `yunhan-deploy/apps.conf` | 应用注册（域名、端口变量、健康路径），`deploy.sh` 与 SSL 按此识别 |
| `yunhan-deploy/nginx/conf.d/yunhan-ems.conf` 等 3 个 | 各域名站点与 WS 透传（换客户域名改 `server_name`、证书路径与 `.env` 中 `EMS_CORS_ALLOWED_ORIGINS`） |
| `yunhan-deploy/scripts/{ensure-ems-db,ems-seed,selfcheck,deploy,backup,resource-report}.sh` | 建库 / 场景种子 / 自检 / 部署 / 备份 / 资源 |
| `yunhan-deploy/.github/workflows/{sync-base,deploy-global,deploy-yunhan-ems,deploy-ems-simulators,rollback,setup-ssl,backup}.yml` | 全部手动或定时工作流 |
| `yunhan-ems/deploy/README.md` | 路线 B 单机 compose 部署（MySQL / PG、环境变量、备份恢复、HTTPS、排障） |
| `yunhan-ems/edge/config/default.toml` 与 `edge/crates/edge-gateway` | 现场边缘配置与二进制 |
| `yunhan-ems/api/yunhan-ems-api/src/handlers/{edge.rs,ems/channel.rs,ems/gateway_key.rs,ems/gateway_cert.rs}` | 机对机通道 / WS 下行 / 密钥 / 证书接口 |
| `yunhan-ems/api/yunhan-ems-api/src/middleware.rs` | 网关三种凭据的验签与防重放 |

### B. 已知边界（请如实告知实施与客户）

1. **旧库不补种子**：`ensure-ems-db.sh` 只对全新库导入 SQL；已有库缺新种子需手工补（第 7.7 节）。
2. **TDengine 不在备份范围**；备份只到本机 `/var/backups/yunhan`。
3. **演示默认是「能跑」不是「能公开」**：admin 口令、验证码、模拟器口令、legacy 共享密钥都要按 9.4 收紧。
4. **`/ems/gateways/config` 按项目下发全部点位**（未按网关筛选）；同项目多网关、不同网关接不同设备时，网关侧只处理自己配置的设备。
5. **无 edge Dockerfile / 镜像流水线**；交付用二进制 + systemd，容器化需自建镜像并注意 6.4 的约束。
6. **mTLS 只有网关级，没有设备级证书**；设备级只有 HMAC 密钥。
7. **`ems_device.gateway_id` 可空**，不绑网关能保存但不会有数据。
8. **模拟器 Web 新增设备是内存态**，容器重启丢失；持久化改场景 YAML 重部署。
9. **命名不统一**：设备协议短码（`modbus`）与驱动编码（`modbus-tcp`）不同名；演示种子有历史写法（`modbus_tcp` / `bacnet_ip`）。
10. **模拟器账号 ≠ 模拟器 Web 登录账号**：`--username/--password` 是自举到 EMS 用的账号，Web 登录用 `SIM_WEB_USER` / `SIM_WEB_PASSWORD`。
