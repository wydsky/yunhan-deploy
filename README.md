# yunhan-deploy — 云瀚项目部署仓库

统一存放部署配置：**GitHub Actions 构建镜像 → 推送到镜像仓库 → SSH 到服务器切换容器**。
业务代码仍在各项目的 Gitee 仓库，本仓库只管"怎么跑起来"。

## 当前纳管

| 应用 | 源码（Gitee） | 域名 | 宿主机端口 | 容器 | 数据库 |
|---|---|---|---|---|---|
| yunhan-web | `yunhaninfo/yunhan-web` | https://www.yunhanxx.com | 127.0.0.1:10080 | `yunhan-web` | — |
| yunhan-admin | `yunhaninfo/yunhan-admin` | https://admin.yunhanxx.com | 127.0.0.1:10081 | `admin-api` + `admin-web` | `yunhan_admin` |
| yunhan-spar | `yunhaninfo/yunhan-spar` | https://spar.yunhanxx.com | 127.0.0.1:10082 | `spar-api` + `spar-web` | `yunhan_spar` |

共享基础设施（同一台 4C4G 服务器）：

- **PostgreSQL 17**：`127.0.0.1:15432`，一实例两库（`yunhan_admin` / `yunhan_spar`）
- **Redis 7**：`127.0.0.1:16379`，admin 用 db 0、spar 用 db 1

```
公网 80/443 ──▶ 宿主机 nginx（TLS 终结、HSTS、ACME、301）
                    ├─ www.yunhanxx.com   → 127.0.0.1:10080  yunhan-web（静态）
                    ├─ admin.yunhanxx.com → 127.0.0.1:10081  admin-web(Nginx) ─/api/→ admin-api:8080
                    └─ spar.yunhanxx.com  → 127.0.0.1:10082  spar-web(Nginx)  ─/api/→ spar-api:8080
                                                                      │
                                          yunhan-net（容器内网） ◀────┴── postgres / redis
```

> admin / spar 的镜像直接复用各自源码仓库里的 `deploy/Dockerfile.backend` 与
> `deploy/Dockerfile.frontend`（不在本仓库复制一份，避免与源码漂移），
> 每个应用构建两个镜像：`<app>-api`（Rust 静态二进制）与 `<app>-web`（Nginx + 前端产物）。

## 目录结构

```
.
├── .github/workflows/
│   ├── deploy.yml                 # yunhan-web：构建镜像 → 推送 → rsync + SSH 部署
│   ├── deploy-admin.yml           # yunhan-admin：构建 api + web 两个镜像并部署
│   └── deploy-spar.yml            # yunhan-spar：构建 api + web 两个镜像并部署
├── docker-compose.yml             # 生产编排（全部只绑 127.0.0.1）
├── .env.example                   # 环境配置模板（真实 .env 只在服务器，绝不入库）
├── apps/
│   └── yunhan-web/
│       ├── Dockerfile             # 静态站镜像（nginx:1.29-alpine）
│       └── nginx.conf             # 容器内 nginx（静态托管）
├── initdb/postgres/
│   ├── 01-init-databases.sh       # 首次初始化：导入两套 schema 到两个库
│   └── sql/
│       ├── admin/01_yunhan_schema.sql   # 摘自 yunhan-admin 仓库（PG 版快照）
│       └── spar/01_yunhan_schema.sql    # 摘自 yunhan-spar 仓库（PG 版快照）
├── nginx/                         # 宿主机 nginx（反代 + SSL 终结）
│   ├── conf.d/
│   │   ├── 00-default.conf        # 80 兜底：仅 ACME 校验，其余 404
│   │   ├── yunhan-web.conf        # www.yunhanxx.com
│   │   ├── yunhan-admin.conf      # admin.yunhanxx.com
│   │   └── yunhan-spar.conf       # spar.yunhanxx.com
│   └── snippets/ssl-params.conf   # 通用 TLS 参数
├── scripts/
│   ├── bootstrap.sh               # 服务器一次性初始化（docker/nginx/certbot/ufw/swap）
│   ├── setup-ssl.sh               # 首次签发 Let's Encrypt 证书（webroot）
│   ├── deploy.sh                  # 部署：拉镜像 → 起容器 → 健康检查 → nginx → 记录版本
│   └── rollback.sh                # 回滚到上一版本
└── docs/
    └── 服务器规划.md              # 4 核 4G 单机的资源/端口/安全规划
```

## 部署原理

1. 触发 workflow（push 本仓库 `main`，或手动 `workflow_dispatch` 指定源码 ref）
2. Actions 从 Gitee clone 对应源码，用源仓库自带的 Dockerfile 构建镜像
3. 镜像推到 GHCR，**tag = 源码 commit SHA（12 位）**，不使用 `latest`
4. Actions 用 rsync 把本仓库同步到服务器 `/opt/yunhan-deploy`，SSH 执行 `scripts/deploy.sh <app> <tag>`
5. 服务器：`docker compose pull` → `up -d` → 健康检查 → 更新并 reload 宿主机 nginx → 记录版本
6. 健康检查失败自动回滚到上一个版本（`deploy.sh` 内用 `flock` 串行，多个部署同时触发不会打架）

> 源码版本（第 3 步的 tag）与镜像一一对应，回滚就是切回旧 tag，可复现。
> 对 admin / spar：`<app>-api` 与 `<app>-web` 共用同一个 tag，始终是同一份源码构建的。

---

## 首次上线（一次性）

### 0. 前置

- 服务器：Ubuntu 22.04 / 24.04，公网 IP，SSH 可登录
- DNS：以下三条 A 记录都指向服务器 IP（均已备案）
  - `www.yunhanxx.com`、`admin.yunhanxx.com`、`spar.yunhanxx.com`
- 腾讯云安全组放行 22 / 80 / 443
- GitHub 上已创建空仓库 `yunhan-deploy`

### 1. 服务器初始化

```bash
# 把本仓库放到服务器
sudo git clone <本仓库地址> /opt/yunhan-deploy
cd /opt/yunhan-deploy
sudo ./scripts/bootstrap.sh          # 装 docker / nginx / certbot / ufw / 2G swap
```

### 2. 填写服务器 `.env`

```bash
cd /opt/yunhan-deploy
sudo cp .env.example .env
sudo vim .env
```

必填项（留空时 `docker compose` 会直接报错退出）：

| 变量 | 说明 |
|---|---|
| `IMAGE_REGISTRY` | `ghcr.io/<你的 GitHub 用户名小写>` |
| `POSTGRES_PASSWORD` | PostgreSQL 口令（`openssl rand -hex 24`） |
| `REDIS_PASSWORD` | Redis 口令（`openssl rand -hex 24`） |
| `ADMIN_JWT_SECRET` | yunhan-admin 的 JWT 密钥（`openssl rand -hex 32`） |
| `SPAR_JWT_SECRET` | yunhan-spar 的 JWT 密钥（`openssl rand -hex 32`，与 admin 不同） |
| `ACME_EMAIL` | Let's Encrypt 通知邮箱 |

> `.env` 每行只写 `KEY=VALUE`，**不要写行尾注释**（Compose 会把 `# ...` 当成值的一部分）。

生成随机值的快捷写法：

```bash
for k in POSTGRES_PASSWORD REDIS_PASSWORD; do
  sed -i "s|^$k=.*|$k=$(openssl rand -hex 24)|" .env
done
for k in ADMIN_JWT_SECRET SPAR_JWT_SECRET; do
  sed -i "s|^$k=.*|$k=$(openssl rand -hex 32)|" .env
done
```

### 3. 签发证书（三个域名各签一次）

```bash
sudo ./scripts/setup-ssl.sh www.yunhanxx.com
sudo ./scripts/setup-ssl.sh admin.yunhanxx.com
sudo ./scripts/setup-ssl.sh spar.yunhanxx.com
```

每个域名会得到 `/etc/letsencrypt/live/<域名>/`，续期由 certbot.timer 自动完成
（已带 reload nginx 的 deploy hook）。**域名未解析到本机前，签发必然失败**。

### 4. 配置 GitHub Secrets

仓库 → Settings → Secrets and variables → Actions → New repository secret：

| Secret | 必填 | 说明 |
|---|---|---|
| `DEPLOY_HOST` | ✅ | 服务器公网 IP |
| `DEPLOY_SSH_KEY` | ✅ | 部署用 SSH 私钥（对应公钥已写入服务器 `authorized_keys`） |
| `DEPLOY_PORT` | 否 | SSH 端口，默认 22 |
| `DEPLOY_USER` | 否 | SSH 用户名，默认 `root`；非 root 用户需能 `sudo` |

可选：Settings → Environments → 新建 `production`（可加保护/审批）。
三个 workflow 共用同一套 Secrets。

### 5. 触发首次部署

Actions 页面依次运行（**建议先 admin，再 spar，最后 web**；admin/spar 任何一个先跑都会把共享 postgres/redis 拉起来并完成首次建库）：

| Workflow | 说明 |
|---|---|
| `Deploy yunhan-web` | 静态站 |
| `Deploy yunhan-admin` | 构建 `yunhan-admin-api` + `yunhan-admin-web`，启动 `admin-api` / `admin-web`、`postgres`、`redis` |
| `Deploy yunhan-spar` | 构建 `yunhan-spar-api` + `yunhan-spar-web`，启动 `spar-api` / `spar-web` |

成功后分别访问：

- https://www.yunhanxx.com
- https://admin.yunhanxx.com
- https://spar.yunhanxx.com

**首次启动生成的初始账号（务必第一时间改密）：**

- yunhan-admin：`admin / admin123`
- yunhan-spar：租户端 `work_admin / admin123`（租户编码 `default`）；平台端 `admin / admin123`（`/platform/login`）

### 6. 镜像可见性（重要）

GHCR 包默认私有，服务器匿名拉取会失败。以下 5 个包都要处理：

`yunhan-web`、`yunhan-admin-api`、`yunhan-admin-web`、`yunhan-spar-api`、`yunhan-spar-web`

二选一：

- **推荐**：GitHub → 个人头像 → Packages → 对应包 → Package settings → Change visibility → **Public**
- 或者：在服务器 `.env` 填 `REGISTRY_USER=<github 用户名>` 与 `REGISTRY_TOKEN=<有 read:packages 的 PAT>`，deploy.sh 会自动 `docker login`

---

## 日常发布

```bash
# 1) 在对应项目的 Gitee 仓库：dev → test → main 合并
# 2) 部署：Actions → 对应 workflow → Run workflow → ref 选 main（或 push 本仓库 main）
```

| 触发 | 效果 |
|---|---|
| push 本仓库 `main` 且改动 `docker-compose.yml` / 对应站点配置 / 对应 SQL / 对应 workflow | 自动构建并部署对应应用 |
| 只改 nginx 配置或 compose | 对应 workflow 会跑一遍（源码未变时镜像层命中缓存，很快） |
| 想用 `dev` / `test` 的内容试部署 | 手动 dispatch，ref 填 `dev` / `test` |

## 数据库与数据

- 首次启动（`yunhan-postgres-data` 数据卷为空）时，`initdb/postgres/01-init-databases.sh`
  自动创建 `yunhan_spar` 并分别导入 `sql/admin/*.sql`、`sql/spar/*.sql`。
  **只在首次初始化执行一次**；之后改本仓库里的 SQL 不会自动生效，schema 变更请走项目迁移或手工 SQL。
- `initdb/postgres/sql/` 是两项目 `deploy/initdb/postgres/` 的快照，schema 有更新时需手动同步；
  严禁在已有数据的服务器上删 `yunhan-postgres-data` 卷来"重建"（会清空业务数据）。
- 上传文件在命名卷 `yunhan-admin-upload` / `yunhan-spar-upload`。
- 备份（在服务器执行）：

```bash
# 数据库
docker exec yunhan-postgres pg_dump -U yunhan -Fc yunhan_admin > /var/backups/admin-$(date +%F).dump
docker exec yunhan-postgres pg_dump -U yunhan -Fc yunhan_spar  > /var/backups/spar-$(date +%F).dump
# 上传文件
docker run --rm -v yunhan-admin-upload:/data -v /var/backups:/backup alpine \
  tar czf /backup/admin-upload-$(date +%F).tgz -C /data .
```

## 回滚

```bash
# 服务器上执行
cd /opt/yunhan-deploy
sudo ./scripts/rollback.sh yunhan-admin              # 回到上一个成功版本
sudo ./scripts/deploy.sh yunhan-admin <旧tag>        # 或指定任意历史 tag
sudo ./scripts/rollback.sh yunhan-web                # 其它应用同理
```

当前/上一版本记录在 `state/<app>.current`、`state/<app>.previous`，历史在 `state/<app>.history`。
（注意：回滚本身也是一次部署，`current` / `previous` 会互换，再次 rollback 会切回原版本。）

---

## 接入新应用

1. 决定镜像来源：复用源码仓库的 Dockerfile，或在本仓库 `apps/<app>/` 放 `Dockerfile`
2. `docker-compose.yml`：新增 service，端口按 `docs/服务器规划.md` 的分配表
3. `nginx/conf.d/<app>.conf`：站点配置（复制 `yunhan-web.conf` 或 `yunhan-admin.conf` 改域名 / 上游端口 / 证书路径）
4. 复制 `.github/workflows/deploy.yml` → `deploy-<app>.yml`，改应用名、源码地址、路径过滤
5. `scripts/deploy.sh` 的 `case` 增加该应用的 service 列表、域名、端口、健康检查路径
6. `.env.example` 增加端口与密钥变量
7. 参考 admin / spar：多容器应用要写好 `depends_on` 健康检查与共享卷

## 本地自检

```bash
bash -n scripts/*.sh initdb/postgres/*.sh
IMAGE_REGISTRY=ghcr.io/x IMAGE_TAG=abc123 \
POSTGRES_PASSWORD=x REDIS_PASSWORD=x ADMIN_JWT_SECRET=x SPAR_JWT_SECRET=x \
  docker compose --env-file .env.example config >/dev/null
python -c "import yaml,glob; [yaml.safe_load(open(f,encoding='utf-8')) for f in glob.glob('.github/workflows/*.yml')]"
```

服务器规划（4 核 4G 资源预算、端口表、数据库与备份、安全基线）见 [docs/服务器规划.md](docs/服务器规划.md)。
