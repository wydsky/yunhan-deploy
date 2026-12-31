# yunhan-deploy — 云瀚项目部署仓库

统一存放部署配置：**GitHub Actions 构建镜像 → 推送到镜像仓库 → SSH 到服务器切换容器**。
业务代码仍在各项目的 Gitee 仓库，本仓库只管"怎么跑起来"。

> ## 部署规则（必读）
>
> 1. **服务器部署只用 `deploy` 用户**，不用 root；root SSH 登录在上线稳定后禁用。
> 2. **首次初始化**（创建用户、装 Docker、安装证书辅助脚本）允许在服务器上由 root 操作，仅一次；之后证书签发与 nginx 站点挂载由 Actions 自动完成。
> 3. **此后所有部署与变更**（容器、镜像、nginx、脚本、SQL、compose、备份脚本）一律通过 **GitHub Actions** 完成：
>    改本仓库 → push `main` → 到 GitHub Actions 手动触发对应 workflow，**禁止在服务器上手工改这些文件**。
>    - 应用版本发布 → 对应应用的 `Deploy <app>` workflow（部署前自动签发/挂载该应用域名证书）
>    - 证书/站点挂载单独检查或补签 → **`Setup SSL`** workflow（幂等；通常不需要单独点）
>    - 订单管家演示数据（写入/刷新/清空/查看）→ **`Orderly 演示数据`** workflow（`seed` / `clear` / `status`；数据与 `demo` 命令随 yunhan-orderly 镜像发布，本仓库只做触发）
>    - 智慧能源 EMS（`ems.yunhanxx.com`）与两个体验场景模拟器（`farm-sim` / `pge-sim`）→ **`Deploy yunhan-ems`** → **`EMS 场景导入`** → **`Deploy EMS Simulators`**（首次步骤见 `docs/yunhan-ems上线手册.md`）
>    - 全局文件（`nginx/`、`scripts/`、`docker-compose.yml`、`apps.conf`、`initdb/`、备份脚本）→ 统一走 **`Deploy Global Config`** workflow（不随某个应用部署）
> 4. **服务器上唯一允许的手工改动是 `/opt/yunhan-deploy/.env`**（环境变量 / 密钥），
>    以 `deploy` 身份编辑，权限 `600`；所有 workflow 都不会覆盖它。
> 5. 回滚同样走 Actions（`Rollback` workflow），不在服务器上手工切版本。

## 文档导航

| 你是要…… | 看这份 |
|---|---|
| **第一次上线（运维小白照做）**：每一步在哪台机器、用哪个用户、在哪个目录、敲什么命令、预期输出、报错怎么办 | [docs/首次上线操作手册.md](docs/首次上线操作手册.md) |
| **新增一个项目（含新域名和证书）**：只需改 5 个文件，无需改部署脚本 | [docs/新增应用操作手册.md](docs/新增应用操作手册.md) |
| 服务器资源 / 端口 / 安全基线 / 目录规划 | [docs/服务器规划.md](docs/服务器规划.md) |
| 本文档（原理、变更规则、数据库、回滚） | README（当前页） |

## 公开仓库与敏感信息红线

本仓库是 **Public**（任何人可见、可搜索、可克隆），敏感信息只允许存在两个地方：
**服务器 `/opt/yunhan-deploy/.env`**（`deploy` 用户，权限 `600`）与 **GitHub Actions Secrets**。

| 禁止入库 | 说明 |
|---|---|
| 真实 `.env`、`*.pem` / `*.key` / `*.p12` / `id_rsa*` 等密钥文件 | `.gitignore` 已忽略；全局同步白名单不含 `.env`，`.env` 从不入库、不传输 |
| 真实口令、私钥、PAT、SMTP/SMS 账密、云厂商 AK/SK | 只写进 `.env` 或 Actions Secrets；`.env.example` 里对应变量**必须留空** |
| 服务器公网 IP、真实客户数据、数据库转储 | 文档里用 `<服务器IP>`、`admin@example.com` 等占位符 |
| 能定位到个人的内部信息 | 提交记录里的作者姓名与邮箱也是公开的 |

已配置的三道防线：

1. **GitHub Secret scanning + Push protection**：已在仓库 Settings → Code security 中启用，推送含已知格式密钥的提交会被 GitHub 直接拒绝。
2. **CI 门禁**：`.github/workflows/secret-scan.yml` 在 push / PR 时运行 `scripts/secret-scan.sh --history`，扫描工作区与全部提交历史。
3. **本地自检**：提交前执行 `bash scripts/secret-scan.sh --history`，通过再 push。

> **默认账号也是公开信息**：`initdb/postgres/sql/` 里的种子账号（`admin`、`work_admin`、`demo`）与默认口令
> `admin123` 随源码公开。当前所有部署系统均为**演示系统**，保留默认口令即可、无需改密；
> 若后续某套系统要正式对外开放，请登录改密并在 `.env` 开启 `ENFORCE_INITIAL_PASSWORD_CHANGE=true`（详见 `docs/首次上线操作手册.md` 8.7）。

## 当前纳管

| 应用 | 源码（Gitee） | 域名 | 宿主机端口 | 容器 | 数据库 |
|---|---|---|---|---|---|
| yunhan-web | `yunhaninfo/yunhan-web` | https://www.yunhanxx.com | 127.0.0.1:10080 | `yunhan-web` | — |
| yunhan-admin | `yunhaninfo/yunhan-admin` | https://admin.yunhanxx.com | 127.0.0.1:10081 | `admin-api` + `admin-web` | `yunhan_admin` |
| yunhan-spar | `yunhaninfo/yunhan-spar` | https://spar.yunhanxx.com | 127.0.0.1:10082 | `spar-api` + `spar-web` | `yunhan_spar` |
| yunhan-orderly | `yunhaninfo/yunhan-orderly` | https://orderly.yunhanxx.com | 127.0.0.1:10084 | `orderly-api` + `orderly-web` | `yunhan_orderly` |
| yunhan-ems | `yunhaninfo/yunhan-ems` | https://ems.yunhanxx.com | 127.0.0.1:10085 | `ems-api` + `ems-web` | `yunhan_ems`（共享 PG）+ TDengine |
| yunhan-farm-sim | `yunhaninfo/yunhan-ems-simulator` | https://farm-sim.yunhanxx.com | 127.0.0.1:10086 | `sim-farm` | — |
| yunhan-pge-sim | `yunhaninfo/yunhan-ems-simulator` | https://pge-sim.yunhanxx.com | 127.0.0.1:10087 | `sim-pge` | — |

> 另有 `visit-counter`（Go 单二进制，127.0.0.1:10083，被 `yunhan-web` 站点 `/api/visit` 反代）提供官网访问量计数，见 `visit-counter/` 与 `Deploy visit-counter` workflow。

共享基础设施（同一台 4C4G 服务器）：

- **PostgreSQL 17**：`127.0.0.1:15432`，一实例四库（`yunhan_admin` / `yunhan_spar` / `yunhan_orderly` / `yunhan_ems`；EMS 库由 `scripts/ensure-ems-db.sh` 幂等建库并导入 PG SQL）
- **Redis 7**：`127.0.0.1:16379`，admin 用 db 0、spar 用 db 1、官网访问计数用 db 2、orderly 用 db 3、ems 用 db 4
- **TDengine 3**：`127.0.0.1:16041`，EMS 时序库（仅 EMS 使用，一次性 `tdengine-init` 建库建账号）

```
公网 80/443 ──▶ 宿主机 nginx（TLS 终结、HSTS、ACME、301）
                    ├─ www.yunhanxx.com     → 127.0.0.1:10080  yunhan-web（静态）
                    ├─ admin.yunhanxx.com   → 127.0.0.1:10081  admin-web(Nginx)   ─/api/→ admin-api:8080
                    ├─ spar.yunhanxx.com    → 127.0.0.1:10082  spar-web(Nginx)    ─/api/→ spar-api:8080
                    ├─ orderly.yunhanxx.com → 127.0.0.1:10084  orderly-web(Nginx) ─/api/→ orderly-api:8080
                    ├─ ems.yunhanxx.com     → 127.0.0.1:10085  ems-web(Nginx)     ─/api/→ ems-api:8090
                    ├─ farm-sim.yunhanxx.com→ 127.0.0.1:10086  sim-farm(模拟器 Web)
                    └─ pge-sim.yunhanxx.com → 127.0.0.1:10087  sim-pge(模拟器 Web)
                                                                              │
                                            yunhan-net（容器内网） ◀──────────┴── postgres / redis / tdengine
```

> admin / spar / orderly 的镜像直接复用各自源码仓库里的 `deploy/Dockerfile.backend` 与
> `deploy/Dockerfile.frontend`（不在本仓库复制一份，避免与源码漂移），
> 每个应用构建两个镜像：`<app>-api`（Rust 静态二进制）与 `<app>-web`（Nginx + 前端产物）。

## 服务器账号与权限模型

| 账号 | 用途 | 登录方式 | 权限 |
|---|---|---|---|
| `root` | **仅首次初始化**；之后禁用 SSH 登录 | 部署完成后关闭 | 全部 |
| `deploy` | 所有 GHA 部署与日常备份 | **仅 SSH 密钥**（密码已锁定） | docker 组 + 受限 sudo 白名单 |

`deploy` 的权限由 `scripts/bootstrap.sh` 一次性配置：

- **docker 组**：`docker compose pull / up / logs`、`docker exec` 备份都无需 sudo
- **sudoers 白名单** `/etc/sudoers.d/yunhan-deploy`：只允许免密执行三条命令
  - `/usr/sbin/nginx -t`
  - `/usr/bin/systemctl reload nginx`
  - `/usr/local/sbin/yunhan-setup-ssl`（root 拥有的证书辅助脚本，内部只接受 apps.conf 已注册的合法域名或 `--all`）
- **nginx 站点配置**：`/etc/nginx/conf.d/{00-default,yunhan-*.conf}`、`/etc/nginx/snippets/yunhan-ssl.conf`
  都是指向 `/opt/yunhan-deploy/nginx/...` 的符号链接（`scripts/setup-ssl.sh` 建立，或由 `Deploy <app>` / `Setup SSL` 自动按需建立）。
  所以 `Deploy Global Config` workflow 把全局文件同步到 `/opt/yunhan-deploy` 后，nginx 配置更新自动就位并校验 reload。
- **目录归属**：`/opt/yunhan-deploy`（含 `.env`、`state/`）、`/var/backups/yunhan` 全部归 `deploy:deploy`。

> ⚠️ 安全提示：`deploy` 加入 `docker` 组后，本质上等价于 root（Docker 权限可挂载宿主机目录）。
> 这是"日常部署免 root + 自动化"的必要取舍。因此部署私钥只能保存在管理员本机与 GitHub Secret，
> 不要分发；root 登录禁用后，`deploy` 是唯一远程入口。需要 root 级维护时走腾讯云控制台 VNC。

## 目录结构

```
.
├── .github/workflows/
│   ├── deploy-global.yml          # 全局文件专用（手动）：nginx/ scripts/ compose apps.conf initdb → 校验 + reload + 自检，失败自动恢复
│   ├── deploy.yml                 # yunhan-web：构建镜像 → 推送 → SSH 调服务器 deploy.sh/selfcheck.sh（不 rsync 仓库）
│   ├── deploy-admin.yml           # yunhan-admin：构建 api + web 两个镜像并部署
│   ├── deploy-spar.yml            # yunhan-spar：构建 api + web 两个镜像并部署
│   ├── deploy-orderly.yml         # yunhan-orderly：构建 api + web 两个镜像并部署（部署前幂等建空库）
│   ├── orderly-demo.yml           # yunhan-orderly 演示数据（手动）：调容器内置 `demo` 命令（seed 写入/刷新、clear 清空、status 查看）
│   ├── deploy-yunhan-ems.yml      # yunhan-ems：构建 api + web 两个镜像并部署（部署前建库导 SQL、同步 deploy/demo 场景脚本）
│   ├── ems-seed.yml               # EMS 场景导入（手动）：导入养殖场/光储充场景并回填 project_id、重启已部署模拟器
│   ├── deploy-ems-simulators.yml  # EMS 两个体验场景模拟器（sim-farm / sim-pge）：同镜像双容器部署
│   ├── deploy-visit-counter.yml   # visit-counter：构建 Go 计数服务并部署
│   ├── backup.yml                 # 定时（每天北京时间 03:30）/ 手动触发服务器全局备份（scripts/backup.sh）
│   ├── sync-base.yml              # 手动：把官方基础镜像（postgres / redis / alpine / tdengine / python）同步到 TCR（服务器只从 TCR 拉镜像）
│   └── rollback.yml               # 手动 dispatch：回滚某个应用到上一版本或指定 tag
├── docker-compose.yml             # 生产编排（全部只绑 127.0.0.1）
├── apps.conf                      # 应用注册表：app|services|域名|端口变量|默认端口|健康检查路径
│                                  #   deploy.sh 与 setup-ssl.sh 按它识别应用；新增应用只追加一行
├── .env.example                   # 环境配置模板（真实 .env 只在服务器，绝不入库）
├── apps/
│   ├── yunhan-web/
│   │   ├── Dockerfile             # 静态站镜像（nginx:1.29-alpine）
│   │   └── nginx.conf             # 容器内 nginx（静态托管）
│   └── yunhan-ems-simulator/
│       ├── Dockerfile             # 模拟器 Web 操作台镜像（headless Linux，ems-sim web）
│       └── entrypoint.sh          # 把 compose 环境变量拼成 ems-sim web 参数
├── initdb/postgres/
│   ├── 01-init-databases.sh       # 首次初始化：导入 admin / spar 两套 schema，并创建 orderly 空库
│   └── sql/
│       ├── admin/01_yunhan_schema.sql   # 摘自 yunhan-admin 仓库（PG 版快照）
│       ├── spar/01_yunhan_schema.sql    # 摘自 yunhan-spar 仓库（PG 版快照）
│       └── ems/{01_yunhan_schema,02_quartz,03_yunhan_ems_schema}.sql  # EMS PG schema（ensure-ems-db.sh 导入）
├── nginx/                         # 宿主机 nginx（反代 + SSL 终结；经符号链接被 /etc/nginx 引用）
│   ├── conf.d/
│   │   ├── 00-default.conf        # 80 兜底：仅 ACME 校验，其余 404
│   │   ├── yunhan-web.conf        # www.yunhanxx.com
│   │   ├── yunhan-admin.conf      # admin.yunhanxx.com
│   │   ├── yunhan-spar.conf       # spar.yunhanxx.com
│   │   ├── yunhan-orderly.conf    # orderly.yunhanxx.com
│   │   ├── yunhan-ems.conf        # ems.yunhanxx.com（含 WebSocket 透传）
│   │   ├── yunhan-farm-sim.conf   # farm-sim.yunhanxx.com
│   │   └── yunhan-pge-sim.conf    # pge-sim.yunhanxx.com
│   └── snippets/ssl-params.conf   # 通用 TLS 参数
├── visit-counter/                 # 官网访问量计数服务（Go 单二进制，复用共享 Redis db 2）
├── scripts/
│   ├── bootstrap.sh               # 服务器一次性初始化（root）：软件/用户/目录/sudoers/ufw/swap
│   ├── setup-ssl.sh               # 签 Let's Encrypt 证书 + 挂载 nginx 站点（root；装为 /usr/local/sbin/yunhan-setup-ssl）
│   ├── install-ssl-helper.sh      # 一次性（root）：安装上述辅助脚本 + sudoers 白名单（bootstrap 自动调用）
│   ├── harden-ssh.sh              # 上线稳定后禁用 root SSH 登录与密码登录（root，一次性）
│   ├── deploy.sh                  # 应用部署（deploy）：拉镜像 → 起容器 → 健康自检 → nginx reload/HTTPS 自检 → 记录版本；失败自动回滚容器
│   ├── rollback.sh                # 回滚到上一版本/指定 tag（Rollback workflow 或自检失败时调用）
│   ├── recover.sh                 # 应用部署失败兜底恢复：回到 state/current 版本 + 自检（workflow 失败时调用）
│   ├── selfcheck.sh               # 部署后只读自检：版本记录 / 容器 healthy / 直连健康 / 经 nginx 的 HTTPS 可达
│   ├── global-apply.sh            # 全局配置应用与自检（Deploy Global 调用）：compose 语法 / nginx -t+reload / 已部署应用逐个 selfcheck
│   ├── global-recover.sh          # 全局配置失败恢复：从 state/global-prev 还原 nginx/scripts/compose/apps.conf 并 reload
│   ├── ensure-pg-db.sh            # 幂等确保共享 PG 中存在指定空库（orderly 等新应用首次上线前调用）
│   ├── ensure-ems-db.sh           # 幂等建 yunhan_ems 库并导入 EMS 的 3 个 PG SQL
│   ├── ems-seed.sh                # 导入养殖场/光储充体验场景、回填 project_id、重启已部署模拟器（可重复执行）
│   ├── deploy-visit-counter.sh    # visit-counter 部署（pull + up + healthz 自检，失败自动回滚）
│   ├── resource-report.sh         # 资源水位巡检（只读）：宿主机内存/swap + 每容器占用/上限 + 容器状态
│   ├── backup.sh                  # 全局备份（Backup workflow 调用）：PostgreSQL / Redis / 上传卷 / .env + 过期清理
│   ├── lib.sh                     # 公共函数：apps.conf 解析 / 健康检查 / HTTPS 检查
│   ├── secret-scan.sh             # 敏感信息门禁（工作区 / --history 全历史）
│   └── ci/
│       └── clone-gitee.sh         # Actions 构建阶段从 Gitee 拉源码（GITEE_USER/GITEE_TOKEN 认证）
└── docs/
    ├── 首次上线操作手册.md        # 面向小白：逐步照做（用户/目录/命令/预期输出/排错）
    ├── 新增应用操作手册.md        # 接入新项目 / 新域名 / 新证书的完整步骤（含脚本化复制命令）
    ├── yunhan-orderly上线手册.md  # 订单管家上线与演示数据
    ├── yunhan-ems上线手册.md      # EMS 云端/单机/边缘/设备接入/验收/运维
    └── 服务器规划.md              # 4 核 4G 单机的资源/端口/安全规划
```

## 部署原理

### A. 应用部署（`Deploy yunhan-web` / `Deploy yunhan-admin` / `Deploy yunhan-spar` / `Deploy yunhan-orderly` / `Deploy visit-counter`）

> 只做"构建镜像 + 切换该应用容器"，**不再 rsync 任何仓库文件**；全局文件由 `Deploy Global Config` 单独维护。

1. 手动触发 workflow（Actions → 对应 Deploy workflow → **Run workflow**，可指定源码 ref；push `main` 不会自动部署）
2. Actions 用 `scripts/ci/clone-gitee.sh` 从 Gitee 拉取对应源码（私有仓库经 Secrets `GITEE_USER` / `GITEE_TOKEN` 认证；凭据走 `http.extraHeader`，不进 URL、不落 `.git/config`），再用源仓库自带的 Dockerfile 构建镜像
3. 镜像推到腾讯云 TCR（`ccr.ccs.tencentyun.com/yunhan/<镜像名>:<tag>`，Secrets `TCR_USERNAME` / `TCR_PASSWORD` 登录），**tag = 源码 commit SHA（12 位）**，不使用 `latest`
4. Actions 以 **`deploy` 用户** SSH 到服务器执行 `bash scripts/deploy.sh <app> <tag>`，再执行 `bash scripts/selfcheck.sh <app> <tag>` 复核
5. 服务器 `deploy.sh`：`docker compose pull --quiet`（单次超时 `PULL_TIMEOUT=300s`，失败/超时自动重试 `PULL_RETRIES=2` 次，避免非 TTY 日志刷屏或无限卡住）→ `up -d` → 直连健康自检（`http://127.0.0.1:<端口><health_path>`，轮询 60s）→ `nginx -t` + reload → HTTPS 可访问自检（`https://<域名><health_path>`，`curl --resolve` 强制到 127.0.0.1，验证 TLS + 反代 + 后端全链路）→ 全部通过才记录版本
6. 失败自动回滚容器：切回 `state/<app>.current` 记录的上一版本 → 再次健康 + HTTPS 自检（首次部署失败则停止本次容器）。workflow 还有兜底：`selfcheck.sh` 不通过 → `rollback.sh` 回上一版；部署步骤异常 → `recover.sh` 确保回到上一成功版本。（`deploy.sh` 内用 `flock` 串行，多个部署同时触发不会打架）

> 前提：服务器上 `/opt/yunhan-deploy` 的全局文件（compose / apps.conf / nginx / scripts）由 `Deploy Global Config` workflow 同步（首次由步骤 3 的 git clone 放入）。改了全局文件要先跑 `Deploy Global Config` 再跑应用部署。

### B. 全局配置更新（`Deploy Global Config`，手动 workflow_dispatch）

> 管「不属于某个应用」的文件：`nginx/`（全部站点 + snippets）、`scripts/`、`docker-compose.yml`、`apps.conf`、`initdb/`、`.env.example`。与单个应用的 Deploy workflow 彻底分开，互不干扰。

1. 手动触发 `Deploy Global Config`（push `main` 不会自动触发）
2. Actions 以 `deploy` 用户 SSH：先备份服务器当前全局文件到 `state/global-prev/` → 只 rsync 上述路径（不碰 `.env`、`state/`）
3. 服务器 `scripts/global-apply.sh`：校验 `docker-compose.yml` 语法（`docker compose config --quiet`）→ `nginx -t` + reload → 对已部署应用（存在 `state/<app>.current`）逐个执行 `selfcheck.sh`
4. 任一步失败：`scripts/global-recover.sh` 从 `state/global-prev` 还原 nginx / scripts / compose / apps.conf 并 reload nginx；workflow 也有兜底恢复步骤（含服务器还没有 `global-recover.sh` 时内联恢复）
5. 与 `deploy.sh` 共用服务器锁 `state/.deploy.lock`：全局更新与应用部署自动串行，不会互相踩

### C. 数据备份（`Backup`，每天北京时间 03:30 定时 + 手动）

- `.github/workflows/backup.yml` 定时（cron `30 19 * * *` UTC）或手动触发，SSH 以 `deploy` 执行 `scripts/backup.sh`
- 备份内容：PostgreSQL 各库 `pg_dump -Fc`、Redis 快照、上传数据卷 tar.gz、`.env`（600）；默认保留 14 天（`BACKUP_KEEP_DAYS`），写入 `/var/backups/yunhan`
- 脚本可通过 `Deploy Global Config` 随 `scripts/` 一起更新；`BACKUP_PG_DBS` / `BACKUP_UPLOAD_VOLUMES` 在服务器 `.env` 按需追加（默认已含现有 3 库 3 卷）
- 注意：GitHub 公共仓库 60 天无提交会被停用 schedule，需要时手动 Run 或保持仓库有提交

> 源码版本（应用部署第 3 步的 tag）与镜像一一对应，回滚就是切回旧 tag，可复现。
> 对 admin / spar / orderly：`<app>-api` 与 `<app>-web` 共用同一个 tag，始终是同一份源码构建的。

---

## 首次上线（一次性）

> 📖 **第一次操作请直接看 [docs/首次上线操作手册.md](docs/首次上线操作手册.md)**：
> 每一条命令都写明了「哪台机器 · 哪个用户 · 哪个目录」，附预期输出和常见报错处理。
> 下面是流程概览，供复习时快速查阅。

### 0. 前置

- 服务器：Ubuntu 22.04 / 24.04，公网 IP，当前可用 root（或 sudo 用户）SSH 登录
- DNS：以下四条 A 记录都指向服务器 IP
  - `www.yunhanxx.com`、`admin.yunhanxx.com`、`spar.yunhanxx.com`、`orderly.yunhanxx.com`
- 腾讯云安全组 / UFW 放行 22 / 80 / 443
- GitHub 仓库：`https://github.com/wydsky/yunhan-deploy`
  - **建议设为 Public**（仓库不含任何密钥），这样下面服务器 `git clone` 可以直接匿名克隆
  - 若保持 Private：clone 改用带访问令牌的地址
    `https://<GitHub用户名>:<有 repo 读权限的 PAT>@github.com/wydsky/yunhan-deploy.git`
    （或给服务器配 deploy key），并注意不要把带 token 的地址写进文档/日志

### 1. 本地生成部署密钥（管理员电脑执行一次）

```bash
ssh-keygen -t ed25519 -C "github-actions@yunhan-deploy" -f ~/.ssh/yunhan_deploy -N ""
cat ~/.ssh/yunhan_deploy.pub          # 公钥：写到服务器 deploy 的 authorized_keys
cat ~/.ssh/yunhan_deploy              # 私钥：全文填到 GitHub Secret DEPLOY_SSH_KEY（勿外传）
```

- 私钥 `~/.ssh/yunhan_deploy` 只留在管理员电脑 + GitHub Secret
- 公钥 `~/.ssh/yunhan_deploy.pub` 是下面 `bootstrap.sh` 的 `DEPLOY_PUBKEY`
- 本机已有别的部署密钥可复用，不必重新生成

### 2. 服务器初始化（root，仅这一次）

```bash
# ① 把本仓库放到服务器
sudo git clone https://github.com/wydsky/yunhan-deploy.git /opt/yunhan-deploy
cd /opt/yunhan-deploy

# ② 初始化：装软件 + 创建 deploy 用户（锁定密码、加入 docker 组、写入公钥）
#    + 目录归属 + sudoers 白名单 + ufw + swap
#    把上一行输出的公钥内容整段贴进 DEPLOY_PUBKEY
DEPLOY_PUBKEY='ssh-ed25519 AAAA... github-actions@yunhan-deploy' bash ./scripts/bootstrap.sh
```

`bootstrap.sh` 会创建/配置：

| 项目 | 内容 |
|---|---|
| 用户 | `deploy`（`/bin/bash`，密码锁定，仅 SSH 密钥登录） |
| 组 | `deploy` 加入 `docker` |
| SSH | `/home/deploy/.ssh/authorized_keys` 写入 `DEPLOY_PUBKEY` |
| 目录 | `/opt/yunhan-deploy`、`/var/backups/yunhan` 归 `deploy:deploy` |
| sudoers | `/etc/sudoers.d/yunhan-deploy`：仅 `nginx -t`、`systemctl reload nginx` 与证书辅助脚本 `/usr/local/sbin/yunhan-setup-ssl` |
| 其余 | Docker + compose、nginx、certbot、UFW 22/80/443、2G swap、certbot 续期钩子 |

未传 `DEPLOY_PUBKEY` 时，手动写入公钥：

```bash
echo 'ssh-ed25519 AAAA... github-actions@yunhan-deploy' | sudo tee -a /home/deploy/.ssh/authorized_keys
sudo chown deploy:deploy /home/deploy/.ssh/authorized_keys && sudo chmod 600 /home/deploy/.ssh/authorized_keys
```

### 3. 以 `deploy` 身份填写 `.env`（服务器上唯一的手工改动）

```bash
sudo -iu deploy
cd /opt/yunhan-deploy
cp .env.example .env
chmod 600 .env
vim .env
exit
```

必填项（留空时 `docker compose` 会直接报错退出）：

| 变量 | 说明 |
|---|---|
| `IMAGE_REGISTRY` | 默认已是 `ccr.ccs.tencentyun.com/yunhan`（腾讯云 TCR，命名空间 `yunhan`） |
| `REGISTRY_USER` | TCR「访问凭证」的用户名（拉镜像 `docker login` 用，必填） |
| `REGISTRY_TOKEN` | TCR「访问凭证」的密码（必填；别写进 git，只放服务器 `.env`） |
| `POSTGRES_PASSWORD` | PostgreSQL 口令（`openssl rand -hex 24`） |
| `REDIS_PASSWORD` | Redis 口令（`openssl rand -hex 24`） |
| `ADMIN_JWT_SECRET` | yunhan-admin 的 JWT 密钥（`openssl rand -hex 32`） |
| `SPAR_JWT_SECRET` | yunhan-spar 的 JWT 密钥（`openssl rand -hex 32`，与 admin 不同） |
| `ORDERLY_JWT_SECRET` | yunhan-orderly 的 JWT 密钥（`openssl rand -hex 32`，与其它应用不同） |
| `ACME_EMAIL` | Let's Encrypt 通知邮箱（真实邮箱） |

> `.env` 每行只写 `KEY=VALUE`，**不要写行尾注释**（Compose 会把 `# ...` 当成值的一部分）。
> 以后调环境变量（端口、日志级别、SMTP/短信、口令等）都是改这个文件，再在 Actions 重新部署；不要用 root 改。

以 deploy 身份生成随机值的快捷写法（在 `sudo -iu deploy` 之后）：

```bash
cd /opt/yunhan-deploy
for k in POSTGRES_PASSWORD REDIS_PASSWORD; do
  sed -i "s|^$k=.*|$k=$(openssl rand -hex 24)|" .env
done
for k in ADMIN_JWT_SECRET SPAR_JWT_SECRET ORDERLY_JWT_SECRET; do
  sed -i "s|^$k=.*|$k=$(openssl rand -hex 32)|" .env
done
```

### 4. 证书与 nginx 站点符号链接（已自动化）

`bootstrap.sh` 已安装 root 辅助脚本 `/usr/local/sbin/yunhan-setup-ssl` 并通过 sudoers 仅放行这一条命令。
之后**无需再手工签证书**：`Deploy <app>` 部署前自动按需签发该应用域名并建立 nginx 符号链接；
也可在 Actions 手动 Run **`Setup SSL`** 一次处理 `apps.conf` 中全部域名（幂等）。
证书落在 `/etc/letsencrypt/live/<域名>/`，符号链接指向 `/opt/yunhan-deploy/nginx/...`。

> 存量服务器（早于自动化改造）需以 root 一次性安装辅助脚本：
> `cd /opt/yunhan-deploy && bash scripts/install-ssl-helper.sh`
> 手工备用（自动化不可用时）：`sudo ./scripts/setup-ssl.sh <域名>` 或 `--all`。
续期由 certbot.timer 自动完成（已带 reload nginx 的 deploy hook）。**域名未解析到本机前，签发必然失败**。

### 5. 配置 GitHub Secrets

仓库 → Settings → Secrets and variables → Actions → New repository secret：

| Secret | 必填 | 说明 |
|---|---|---|
| `DEPLOY_HOST` | ✅ | 服务器公网 IP |
| `DEPLOY_SSH_KEY` | ✅ | 部署私钥全文（步骤 1 生成的 `~/.ssh/yunhan_deploy` 内容，含头尾行） |
| `GITEE_USER` | ✅ | Gitee **登录用户名**（不是昵称；对 `yunhaninfo/*` 源码仓库有读取权限的账号） |
| `GITEE_TOKEN` | ✅ | Gitee 私人令牌（Gitee → 设置 → 安全设置 → 私人令牌，勾选 `projects`）；用于 Actions 拉取源码 |
| `TCR_USERNAME` | ✅ | 腾讯云 TCR「访问凭证」用户名；构建后 `docker login ccr.ccs.tencentyun.com` 推镜像 |
| `TCR_PASSWORD` | ✅ | 腾讯云 TCR「访问凭证」密码 |
| `DEPLOY_PORT` | 否 | SSH 端口，默认 22 |
| `DEPLOY_USER` | 否 | 默认 `deploy`；**不要设成 root** |

可选：Settings → Environments → 新建 `production`（可加保护/审批）。所有 workflow 共用同一套 Secrets。

### 6. 验证 `deploy` 登录并触发首次部署

在管理员电脑验证（应看到 `uid=... (deploy)`、docker 正常、nginx -t 成功）：

```bash
ssh -i ~/.ssh/yunhan_deploy deploy@<服务器IP> \
  'id; docker ps >/dev/null && echo docker-ok; sudo -n /usr/sbin/nginx -t'
```

然后到 Actions 页面依次运行（**先 `Sync Base Images`，再 `Deploy Global Config`，然后 admin → spar → orderly → web**；admin/spar 任何一个先跑都会把共享 postgres/redis 拉起来并完成首次建库）：

| Workflow | 说明 |
|---|---|
| `Sync Base Images` | 把官方 `postgres:17-alpine`、`redis:7-alpine`、`alpine:3.20`、`tdengine/tdengine:3.3.6.0`、`python:3.13-slim` 同步到 TCR（服务器访问 docker.io 会超时，必须从 TCR 拉基础镜像；只需首次上线前 / 升级基础镜像版本时跑一次） |
| `Deploy Global Config` | 同步全局文件（nginx / scripts / compose / apps.conf / initdb）并校验 |
| `Deploy yunhan-admin` | 构建 `yunhan-admin-api` + `yunhan-admin-web`，启动 `admin-api` / `admin-web` + 共享 `postgres` / `redis` |
| `Deploy yunhan-spar` | 构建 `yunhan-spar-api` + `yunhan-spar-web`，启动 `spar-api` / `spar-web` |
| `Deploy yunhan-orderly` | 构建 `yunhan-orderly-api` + `yunhan-orderly-web`，启动 `orderly-api` / `orderly-web`（启动时自动迁移建表） |
| `Orderly 演示数据` | 手动选择 `seed`（写入/刷新演示数据）/ `clear`（一键清空演示数据）/ `status`（查看规模）；经服务器上 `yunhan-orderly-api` 容器执行镜像内置 `demo` 命令，数据与 SQL 由 yunhan-orderly 仓库维护并随镜像发布（需先部署含该命令的 orderly 镜像，详见 `docs/yunhan-orderly上线手册.md`「演示数据」章节） |
| `Deploy yunhan-ems` | 构建 `yunhan-ems-api` + `yunhan-ems-web`，幂等建 `yunhan_ems` 库并导入 3 个 PG SQL，启动 `tdengine` / `ems-api` / `ems-web`，同步 `deploy/demo` 到服务器；首次部署同时自动签发 `ems.yunhanxx.com` 证书 |
| `EMS 场景导入` | 手动：导入养殖场 + 光储充体验场景到共享 PG/TDengine，回填 `.env` 的 `EMS_FARM_PROJECT_ID` / `EMS_PGE_PROJECT_ID`，模拟器已部署时重启加载（详见 `docs/yunhan-ems上线手册.md` 第 4 步） |
| `Deploy EMS Simulators` | 构建 `yunhan-ems-simulator` 镜像，启动 `sim-farm` / `sim-pge` 两个容器（`farm-sim.yunhanxx.com` / `pge-sim.yunhanxx.com`） |
| `Deploy yunhan-web` | 静态站 |

> 镜像仓库为腾讯云 TCR（命名空间 `yunhan`）。服务器拉取前由 `deploy.sh` 用 `.env` 的
> `REGISTRY_USER` / `REGISTRY_TOKEN` 自动 `docker login ccr.ccs.tencentyun.com`——这两个值必须在首次部署前填进服务器 `.env`。

成功后分别访问：

- https://www.yunhanxx.com
- https://admin.yunhanxx.com
- https://spar.yunhanxx.com
- https://orderly.yunhanxx.com

> 演示系统默认关闭初始口令校验：compose 中 `ENFORCE_INITIAL_PASSWORD_CHANGE` 默认 `false`（`.env.example` 也填 `false`），admin-api / spar-api / orderly-api 可直接以初始口令 `admin123` 启动，**无需改密**。若服务器旧 `.env` 中显式写过 `ENFORCE_INITIAL_PASSWORD_CHANGE=true`，改成 `false` 或删掉该行即可（见 `docs/首次上线操作手册.md` 8.2）。

**初始账号（演示环境默认口令均为 `admin123`，无需修改即可登录）：**

- yunhan-admin：`admin / admin123`
- yunhan-spar：租户端 `work_admin / admin123`（租户编码 `default`）；平台端 `admin / admin123`（`/platform/login`）
- yunhan-orderly：租户端 `admin / admin123`（租户编码 `default`，另有内置演示账号 `demo`）；平台端 `sys_admin / admin123`（`/platform/login`）

> 订单管家演示数据：部署后库里默认没有业务单据。演示数据与 `demo` 命令由 yunhan-orderly 仓库维护并随其后端镜像发布（SQL 编译期内嵌，不在本仓库保存）。Actions → **`Orderly 演示数据`** → Run workflow → `seed` 写入（可反复刷新）/ `clear` 一键清空 / `status` 查看规模；数据全部带 `DEMO-` 前缀，日期随执行当天平移，清空不会动非演示数据与账号角色。

### 7. 禁用 root 登录（确认上一步成功后执行一次）

前提：① `deploy` 私钥已能登录；② Actions 以 `deploy` 部署至少成功一次。**执行时不要关闭当前 root 会话**。

```bash
cd /opt/yunhan-deploy
sudo ./scripts/harden-ssh.sh
```

脚本会校验 `deploy` 的 `authorized_keys` 非空，然后写入
`/etc/ssh/sshd_config.d/00-yunhan-hardening.conf`（`00-` 前缀保证优先于云镜像的 `50-cloud-init.conf`）：

```
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
```

执行后**立即另开终端**验证 deploy 仍能登录，再关闭 root 会话：

```bash
ssh -i ~/.ssh/yunhan_deploy deploy@<服务器IP> 'id; docker ps >/dev/null && echo docker-ok; sudo -n /usr/sbin/nginx -t'
```

之后 root 仅可通过腾讯云控制台 VNC 进入（应急用）。

### 镜像仓库（腾讯云 TCR）

- 构建 job 推送到 `ccr.ccs.tencentyun.com/yunhan/` 下 7 个仓库：`yunhan-web`、`yunhan-admin-api`、`yunhan-admin-web`、`yunhan-spar-api`、`yunhan-spar-web`、`yunhan-orderly-api`、`yunhan-orderly-web`（另有 `yunhan-visit-counter`）；
- 基础镜像（`postgres`、`redis`、`alpine`）也在 `ccr.ccs.tencentyun.com/yunhan/` 下（由 `Sync Base Images` workflow 从 docker.io 同步，仓库名分别 `postgres`、`redis`、`alpine`）；compose 里所有 image 都带 `${IMAGE_REGISTRY}` 前缀，服务器不直连 docker.io；
- 若 `docker compose up` 报 `failed to resolve reference "docker.io/library/..."` / `i/o timeout`：说明 compose 里还有没走 `${IMAGE_REGISTRY}` 的官方镜像，或基础镜像尚未同步到 TCR（跑 `Sync Base Images`）；
- 登录 TCR 推送用 GitHub Secrets `TCR_USERNAME` / `TCR_PASSWORD`；服务器拉取用 `.env` 的 `REGISTRY_USER` / `REGISTRY_TOKEN`（同一套 TCR 访问凭证）；
- 若 `部署到服务器` 报 `unauthorized` / `denied` / `pull access denied`：核对这些凭据是否与 TCR 控制台「访问凭证」一致，以及 workflow 是否构建并推送成功（镜像 tag 是否存在）；
- 若拉取超时（`PULL_TIMEOUT` × `PULL_RETRIES` 后退出）：在服务器以 `deploy` 测 `curl -I --max-time 10 https://ccr.ccs.tencentyun.com/v2/`（正常返回 `401` 且很快）。

---

## 日常发布与变更规则

```bash
# 1) 在对应项目的 Gitee 仓库：dev → test → main 合并
# 2) 部署：Actions → 对应 workflow → Run workflow → ref 选 main（手动触发，push 不会自动部署）
```

| 触发 | 效果 |
|---|---|
| push 本仓库 `main` | **不会自动部署**；push 后需到 Actions 手动 Run workflow |
| 手动触发 `Deploy <app>`（ref 填 `main`） | 构建该应用镜像并部署容器（不碰全局文件） |
| 想用 `dev` / `test` 的内容试部署 | 手动 Run workflow，ref 填 `dev` / `test` |
| 改了全局文件（`nginx/`、`scripts/`、`docker-compose.yml`、`apps.conf`、`initdb/`、`.env.example`） | **必须**手动触发 `Deploy Global Config` 才会同步生效；改完后先跑它，再按需跑应用部署 |
| 备份 | `Backup` workflow 每天自动跑；也可手动 Run |
| 回滚 | `Rollback` workflow（见下方回滚章节） |

**允许 vs 禁止**（root 禁用后尤其重要）：

| 操作 | 允许 | 说明 |
|---|---|---|
| 改 `.env`（密钥、端口、日志级别、SMTP/短信/备份参数等环境变量） | ✅ 服务器手工 | 以 `deploy` 身份编辑；`chmod 600`；任何 workflow 都不覆盖它；改完在 Actions 重新部署生效 |
| 改 `docker-compose.yml` / `nginx/` / `scripts/` / `initdb/` / 备份脚本 | ❌ 服务器手工 | 改本仓库 → push `main` → Actions 手动 Run **`Deploy Global Config`** |
| 改应用代码 / 镜像 | ❌ 服务器手工 | 在源码仓库合并后，到 Actions 手动 Run 对应 `Deploy <app>` |
| 手动 `docker compose up/down/pull`、改 `/etc/nginx/conf.d/*` 文件、改 systemd | ❌ | 会被下次 GHA 同步覆盖或造成漂移；nginx 文件是符号链接，不要删 |
| 服务器上 `git pull` / 改仓库文件 | ❌ | `Deploy Global Config` 以 Git `main` 为准覆盖；应用 workflow 不更新服务器文件 |
| 查日志 / 看状态 / 只读备份检查 | ✅ | 以 `deploy` 身份 `docker compose logs`、`docker ps`、`docker exec` 等只读/备份操作 |

## 数据库与数据

- 首次启动（`yunhan-postgres-data` 数据卷为空）时，`initdb/postgres/01-init-databases.sh`
  自动创建 `yunhan_spar` 并分别导入 `sql/admin/*.sql`、`sql/spar/*.sql`，同时创建空库 `yunhan_orderly`。
  **只在首次初始化执行一次**；之后改本仓库里的 SQL 不会自动生效，schema 变更请走项目迁移或手工 SQL。
- **yunhan-orderly 的库不在 `initdb` 里放 SQL**：orderly-api 启动时以 `YUNHAN_DATABASE__AUTO_MIGRATE=true`
  自动执行版本化迁移（空库建表 + 种子，存量库只跑增量，记录在 `seaql_migrations`）。
  已初始化的服务器上线前需先幂等建空库：`Deploy yunhan-orderly` workflow 会调
  `scripts/ensure-pg-db.sh` 自动完成（也可手工 `bash scripts/ensure-pg-db.sh yunhan_orderly`）。
- `initdb/postgres/sql/` 是两项目 `deploy/initdb/postgres/` 的快照，schema 有更新时需手动同步；
  严禁在已有数据的服务器上删 `yunhan-postgres-data` 卷来"重建"（会清空业务数据）。
- 上传文件在命名卷 `yunhan-admin-upload` / `yunhan-spar-upload` / `yunhan-orderly-upload`。
- 备份统一走 **`Backup` workflow**（`.github/workflows/backup.yml`：每天北京时间 03:30 定时 + 手动 `Run workflow`），
  由它 SSH 以 `deploy` 执行服务器 `scripts/backup.sh`：
  - PostgreSQL 各业务库 `pg_dump -Fc`（默认 `${ADMIN_DB_NAME}`、`${SPAR_DB_NAME}`、`${ORDERLY_DB_NAME}`，可用 `.env` 的 `BACKUP_PG_DBS` 覆盖）
  - Redis 快照（`redis-cli SAVE` 后导出 `dump.rdb`）
  - 上传卷 `tar.gz`（默认 `yunhan-admin-upload`、`yunhan-spar-upload`、`yunhan-orderly-upload`，可用 `BACKUP_UPLOAD_VOLUMES` 覆盖）
  - `.env` 备份（权限 600，含密钥，勿外传）
  - 默认写入 `/var/backups/yunhan`（目录属 `deploy`，权限 700），保留 14 天（`BACKUP_KEEP_DAYS`，0 = 不清理）
  - 脚本随 `Deploy Global Config` 更新；备份只在本机，尚未接入异地/对象存储
  - 恢复示例：`docker exec -i yunhan-postgres pg_restore -U yunhan -d <db> --clean < postgres-<db>-<TS>.dump`
- 手动补跑一次：Actions → `Backup` → Run workflow；查看备份列表（服务器 · deploy）：`ls -lht /var/backups/yunhan | head`

## 回滚

### 自动回滚 / 自动恢复（失败时，无需人工）

**应用部署失败（容器回滚）**：
- `deploy.sh` 任一步失败（`compose up` / 直连健康检查 / `nginx -t` / `nginx reload` / HTTPS 可访问自检）都会自动切回 `state/<app>.current` 的上一版本 → 再次健康 + HTTPS 自检；结果写入 `state/<app>.history`。
- workflow 兜底：部署后 `selfcheck.sh` 不通过 → `rollback.sh` 回上一版；部署步骤异常 → `recover.sh` 确保回到上一成功版本。
- 首次部署失败（还没有上一版本）：停止本次启动的容器，不让坏版本反复重启。
- 回滚后仍不健康/HTTPS 不通时，Actions 日志和 `state/<app>.history` 会明确标出，需人工按日志排查。

**全局配置失败（全局文件回滚）**：
- `Deploy Global Config` 在同步前把服务器上的 `nginx/`、`scripts/`、`initdb/`、`docker-compose.yml`、`apps.conf` 备份到 `state/global-prev/`。
- `global-apply.sh` 校验 compose 语法、`nginx -t` / reload、对已部署应用逐个 `selfcheck.sh`；任一步失败会自动调用 `global-recover.sh` 还原 `state/global-prev` 并 reload nginx；workflow 也有失败兜底步骤。
- 全局恢复只还原全局文件，不改动应用容器版本（容器由 `state/<app>.current` 决定）。

### 手动回滚

走 GitHub Actions：**Actions → `Rollback` → Run workflow**，`app` 填应用名（`yunhan-web` / `yunhan-admin` / `yunhan-spar` / `yunhan-orderly` 或以后 `apps.conf` 注册的新应用）：

- `tag` 留空 = 回滚到 `state/<app>.previous`（上一个成功版本）
- `tag` 填历史镜像 tag（7~40 位十六进制 commit SHA，一般填 12 位）= 切换到指定版本

回滚与部署共用同一并发组（`deploy-<app>`），不会互相打架；回滚同样会走健康检查与 nginx 重载。
当前/上一版本记录在 `state/<app>.current`、`state/<app>.previous`，历史在 `state/<app>.history`。
（注意：回滚本身也是一次部署，`current` / `previous` 会互换，再次回滚会切回原版本。）

---

## 接入新应用（可扩展性）

> 📖 完整步骤（含可直接复制的 `sed` 命令、compose/nginx/workflow 模板、新域名证书）见
> [docs/新增应用操作手册.md](docs/新增应用操作手册.md)。下面是机制说明。

新增应用**不需要改 `scripts/deploy.sh`、`scripts/setup-ssl.sh`、`scripts/rollback.sh`、`rollback.yml`**：
`deploy.sh` 与 `setup-ssl.sh` 都从 **`apps.conf`**（应用注册表）读取配置，`rollback.yml` 的 `app` 是自由输入（按应用名调用）。

新增一个项目（示例 `yunhan-orderly` / `orderly.yunhanxx.com` / 端口 10084；`yunhan-orderly` 已按此接入；
后续新应用端口从 10085 起、Redis 逻辑库从 db4 起顺延）需要动 5 个地方：

| # | 文件 | 做什么 |
|---|---|---|
| 1 | `apps.conf` | 追加一行：`yunhan-orderly\|orderly-api orderly-web\|orderly.yunhanxx.com\|ORDERLY_WEB_PORT\|10084\|/api/health` |
| 2 | `docker-compose.yml` | 新增 service（端口只绑 `127.0.0.1`；双容器参考 `admin-api`/`admin-web`；必须引用 `x-resources` 锚点 `<<: *res-api` / `*res-web` / `*res-init` 限制单容器内存/CPU） |
| 3 | `nginx/conf.d/<app>.conf` | 复制 `yunhan-admin.conf` 改域名 / 证书路径 / 反代端口（`sed` 一行生成） |
| 4 | `.github/workflows/deploy-<app>.yml` | 复制 `deploy-admin.yml`（双镜像）或 `deploy.yml`（单镜像）改名（`sed` 一行生成） |
| 5 | `.env.example` + 服务器 `.env` | 补端口变量（如 `ORDERLY_WEB_PORT=10084`）与新应用密钥变量 |

服务器侧不再需要登录 root（详见手册）：DNS 加 A 记录 → 以 deploy 补 `.env`（含 `BACKUP_PG_DBS` / `BACKUP_UPLOAD_VOLUMES` 如适用）
→ Actions 手动 Run **`Deploy Global Config`**（同步新 `apps.conf` / `docker-compose.yml` / `nginx/conf.d/<app>.conf` / scripts 并 reload nginx）
→ 触发新应用的 `Deploy` workflow（部署前自动签发新域名证书并挂载 nginx）。
存量服务器若尚未装过证书辅助脚本，需以 root 执行一次 `bash scripts/install-ssl-helper.sh`。

> yunhan-orderly 的完整上线顺序见 [docs/yunhan-orderly上线手册.md](docs/yunhan-orderly上线手册.md)。

## 本地自检

```bash
bash -n scripts/*.sh scripts/ci/*.sh initdb/postgres/*.sh
bash scripts/secret-scan.sh --history   # 敏感信息门禁（提交前必跑）
IMAGE_REGISTRY=ccr.ccs.tencentyun.com/yunhan IMAGE_TAG=abc123 \
POSTGRES_PASSWORD=x REDIS_PASSWORD=x ADMIN_JWT_SECRET=x SPAR_JWT_SECRET=x ORDERLY_JWT_SECRET=x \
  docker compose --env-file .env.example config >/dev/null
python -c "import yaml,glob; [yaml.safe_load(open(f,encoding='utf-8')) for f in glob.glob('.github/workflows/*.yml')]"
# 应用注册表自检：每行 6 个字段，前两列 app/services 不为空，nginx/conf.d/<app>.conf 存在
awk -F'|' '!/^#/ && NF {print $1, NF, ($4 ~ /^[A-Z_]+$/) ? "portvar-ok" : "bad-portvar", ($6 ~ /^\//) ? "health-ok" : "bad-health"}' apps.conf
```

服务器规划（4 核 4G 资源预算、端口表、数据库与备份、安全基线）见 [docs/服务器规划.md](docs/服务器规划.md)。
资源分配按「一台 4C4G 跑约 10 个演示应用」规划：容器默认设内存/CPU 硬顶（API 384m、前端 64m、PG 768m、Redis 256m，`.env` 可用 `API_MEM_LIMIT` 等覆盖），
部署后在服务器运行 `bash scripts/resource-report.sh` 查看实际水位。
