# yunhan-deploy — 云瀚项目部署仓库

统一存放部署配置：**GitHub Actions 构建镜像 → 推送到镜像仓库 → SSH 到服务器切换容器**。
业务代码仍在各项目的 Gitee 仓库，本仓库只管"怎么跑起来"。

## 当前纳管

| 应用 | 源码 | 域名 | 宿主机端口 |
|---|---|---|---|
| yunhan-web | `gitee.com/yunhaninfo/yunhan-web` | https://www.yunhanxx.com | 127.0.0.1:10080 |

## 目录结构

```
.
├── .github/workflows/deploy.yml   # CI/CD：构建镜像 → 推送 → rsync + SSH 部署
├── docker-compose.yml             # 生产编排（只绑 127.0.0.1）
├── .env.example                   # 环境配置模板（真实 .env 只在服务器，绝不入库）
├── apps/
│   └── yunhan-web/
│       ├── Dockerfile             # 静态站镜像（nginx:1.29-alpine）
│       └── nginx.conf             # 容器内 nginx（静态托管）
├── nginx/                         # 宿主机 nginx（反代 + SSL 终结）
│   ├── conf.d/
│   │   ├── 00-default.conf        # 80 兜底：仅 ACME 校验，其余 404
│   │   └── yunhan-web.conf        # 站点：80→443，443 反代到 127.0.0.1:10080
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

1. 触发 workflow（push 本仓库 `main`，或手动 `workflow_dispatch` 指定 yunhan-web 的 ref）
2. Actions 从 Gitee clone yunhan-web 源码，用 `apps/yunhan-web/Dockerfile` 构建镜像
3. 镜像推到 GHCR，**tag = 源码 commit SHA（12 位）**，不使用 `latest`
4. Actions 用 rsync 把本仓库同步到服务器 `/opt/yunhan-deploy`，SSH 执行 `scripts/deploy.sh`
5. 服务器：`docker compose pull` → `up -d` → 健康检查 → 更新并 reload 宿主机 nginx → 记录版本
6. 健康检查失败自动回滚到上一个版本

> 源码版本（第 3 步的 tag）与镜像一一对应，回滚就是切回旧 tag，可复现。

---

## 首次上线（一次性）

### 0. 前置

- 服务器：Ubuntu 22.04 / 24.04，公网 IP，SSH 可登录
- DNS：`www.yunhanxx.com` A 记录指向服务器 IP（已备案）
- 腾讯云安全组放行 22 / 80 / 443
- GitHub 上已创建空仓库 `yunhan-deploy`（建议 public/private 均可，Actions 不需要额外权限）

### 1. 服务器初始化

```bash
# 把本仓库放到服务器
sudo git clone <本仓库地址> /opt/yunhan-deploy
cd /opt/yunhan-deploy
sudo ./scripts/bootstrap.sh          # 装 docker / nginx / certbot / ufw / 2G swap
# 如用非 root 的部署用户，把目录交给它：
# sudo chown -R deploy:deploy /opt/yunhan-deploy
```

### 2. 填写服务器 .env

```bash
cd /opt/yunhan-deploy
sudo cp .env.example .env
sudo vim .env
```

必填：

```ini
IMAGE_REGISTRY=ghcr.io/<你的 GitHub 用户名小写>
ACME_EMAIL=你的邮箱
```

### 3. 签发证书

```bash
sudo ./scripts/setup-ssl.sh www.yunhanxx.com
```

会安装 80 兜底配置并用 webroot 签发 `/etc/letsencrypt/live/www.yunhanxx.com/`。
续期由 certbot.timer 自动完成，已带 reload nginx 的 deploy hook。

### 4. 配置 GitHub Secrets

仓库 → Settings → Secrets and variables → Actions → New repository secret：

| Secret | 必填 | 说明 |
|---|---|---|
| `DEPLOY_HOST` | ✅ | 服务器公网 IP |
| `DEPLOY_SSH_KEY` | ✅ | 部署用 SSH 私钥（对应公钥已写入服务器 `authorized_keys`） |
| `DEPLOY_PORT` | 否 | SSH 端口，默认 22 |
| `DEPLOY_USER` | 否 | SSH 用户名，默认 `root`；非 root 用户需能 `sudo` |

可选：Settings → Environments → 新建 `production`（可加保护/审批）。

### 5. 触发首次部署

- 方式 A（推荐首次）：Actions → Deploy yunhan-web → Run workflow → ref 选 `dev` / `main`
- 方式 B：push 本仓库 `main`

成功后访问 https://www.yunhanxx.com 验证。

### 6. 镜像可见性（重要）

GHCR 包默认私有，服务器匿名拉取会失败。二选一：

- **推荐**：GitHub → 个人头像 → Packages → `yunhan-web` → Package settings → Change visibility → **Public**
- 或者：在服务器 `.env` 填 `REGISTRY_USER=<github 用户名>` 与 `REGISTRY_TOKEN=<有 read:packages 的 PAT>`，deploy.sh 会自动 `docker login`

---

## 日常发布

```bash
# 1) yunhan-web 代码改动：在 Gitee 上从 dev 合到 test 再到 main
# 2) 部署：Actions → Deploy yunhan-web → Run workflow → ref 选 main（或 push 本仓库 main）
```

- 改动**只涉及本仓库**（nginx 配置、compose、脚本）：直接 push `main` 自动触发。
- 想用 `dev` 分支的内容试部署：手动 dispatch，ref 填 `dev`。

## 回滚

```bash
# 服务器上执行
cd /opt/yunhan-deploy
sudo ./scripts/rollback.sh yunhan-web              # 回到上一个成功版本
sudo ./scripts/deploy.sh yunhan-web <旧tag>        # 或指定任意历史 tag
```

当前/上一版本记录在 `state/yunhan-web.current`、`state/yunhan-web.previous`，历史在 `state/yunhan-web.history`。
（注意：回滚本身也是一次部署，`current` / `previous` 会互换，再次 rollback 会切回原版本。）

---

## 接入新应用

1. `apps/<app>/`：放 `Dockerfile`（需要容器内 nginx 再加 `nginx.conf`）
2. `docker-compose.yml`：新增 service，端口按 `docs/服务器规划.md` 的分配表
3. `nginx/conf.d/<app>.conf`：站点配置（复制 `yunhan-web.conf` 改域名 / 上游端口 / 证书路径）
4. 复制 `.github/workflows/deploy.yml` → `deploy-<app>.yml`，改应用名、源码地址、路径过滤
5. `.env.example` 增加端口变量；GitHub Secrets 不需要改动（同一套服务器）

## 本地自检

```bash
bash -n scripts/*.sh
docker compose --env-file .env.example config >/dev/null   # 需先 export IMAGE_REGISTRY/IMAGE_TAG
# 本机构建测试见 apps/yunhan-web/Dockerfile 头部注释
```

服务器规划（4 核 4G 资源预算、端口表、安全基线）见 [docs/服务器规划.md](docs/服务器规划.md)。
