# yunhan-orderly（订单管家）上线手册

> 适用场景：服务器已按 [docs/首次上线操作手册.md](./首次上线操作手册.md) 上线过 `www / admin / spar`，
> 现在通过本仓库把 **yunhan-orderly**（Gitee `yunhaninfo/yunhan-orderly`）接入并上线。
> 所有服务器变更都走 GitHub Actions；服务器上唯一允许的手工改动仍是 `/opt/yunhan-deploy/.env`。
>
> 约定：
> - `本地` = 你的 Windows 电脑 Git Bash，仓库 `D:\AIWorkSpace\projects\yunhan-deploy`
> - `服务器 · deploy` = `ssh -i ~/.ssh/yunhan_deploy deploy@<服务器IP>`
> - 证书签发与 nginx 站点挂载已自动化：Actions 以 deploy 身份经 sudoers 调用 root 辅助脚本
>   `/usr/local/sbin/yunhan-setup-ssl`，**不再需要人工登录 root 执行命令**（存量服务器仅需一次性安装该辅助脚本）

## 接入清单（本仓库已配置好的内容）

| 位置 | 内容 |
|---|---|
| `apps.conf` | `yunhan-orderly\|orderly-api orderly-web\|orderly.yunhanxx.com\|ORDERLY_WEB_PORT\|10084\|/api/health` |
| `docker-compose.yml` | `orderly-upload-init` + `orderly-api` + `orderly-web`；共享 `postgres` / `redis`（db 3）；`ORDERLY_DB_NAME=yunhan_orderly` |
| `nginx/conf.d/yunhan-orderly.conf` | `orderly.yunhanxx.com` 80→443、TLS、反代 `127.0.0.1:10084` |
| `.github/workflows/deploy-orderly.yml` | 构建 `yunhan-orderly-api` / `yunhan-orderly-web` 推送 TCR → 部署前幂等建空库 → `deploy.sh` → `selfcheck.sh` → 失败自动回滚 → 企业微信通知 |
| `.env.example` | `ORDERLY_WEB_PORT=10084`、`ORDERLY_DB_NAME=yunhan_orderly`、`ORDERLY_JWT_SECRET` 等；备份默认清单含 `yunhan_orderly` 与 `yunhan-orderly-upload` |
| `scripts/ensure-pg-db.sh` | 幂等创建空库（只建库，不建表），供 workflow 首次部署调用 |
| `initdb/postgres/01-init-databases.sh` | 未来全新安装时会自动创建 `yunhan_orderly` 空库 |
| `scripts/backup.sh` | 未在 `.env` 显式设置 `BACKUP_*` 时，默认备份范围包含 orderly 的库与上传卷 |

**数据库设计与 admin / spar 不同**：`initdb` 不再放 orderly 的 SQL 快照。`orderly-api`
在容器启动时以 `YUNHAN_DATABASE__AUTO_MIGRATE=true` 自动执行自带的版本化迁移
（`sea-orm-migration`，版本记录在 `seaql_migrations`）：

- 空库：建表（01~06 的幂等版）+ 种子（默认租户 `default`、账号 `admin` / `demo`、平台账号 `sys_admin`、菜单/字典/套餐等）+ 后续增量迁移；
- 存量库：只执行尚未应用的增量迁移；种子迁移检测到 `sys_tenant` 非空会跳过，不覆盖已有数据；
- 迁移失败会阻止进程启动 → 健康检查失败 → 部署自动回滚上一版本。

## 前置检查（本地 · 浏览器）

1. TCR 命名空间 `yunhan` 下确认已存在仓库 `yunhan-orderly-api`、`yunhan-orderly-web`
   （腾讯云 TCR 个人版**不会自动建仓库**；不存在的话新建，设为公开或保持已有拉取凭据方式即可）。
2. Gitee 仓库 `yunhaninfo/yunhan-orderly` 可被 Actions 的 `GITEE_USER` / `GITEE_TOKEN` 读取（与 admin/spar 同一账号，通常无需改）。
3. DNS 添加 A 记录：`orderly` → `<服务器IP>`，等待解析生效（本地 `nslookup orderly.yunhanxx.com`）。

## 第 1 步：补服务器 `.env`（服务器 · deploy）

```bash
cd /opt/yunhan-deploy
grep -q '^ORDERLY_WEB_PORT=' .env || echo 'ORDERLY_WEB_PORT=10084' >> .env
grep -q '^ORDERLY_DB_NAME=' .env || echo 'ORDERLY_DB_NAME=yunhan_orderly' >> .env
grep -q '^ORDERLY_JWT_SECRET=' .env || echo "ORDERLY_JWT_SECRET=$(openssl rand -hex 32)" >> .env
grep -q '^ORDERLY_JWT_EXPIRE_MINUTES=' .env || echo 'ORDERLY_JWT_EXPIRE_MINUTES=720' >> .env
grep -q '^ORDERLY_CAPTCHA_ENABLED=' .env || echo 'ORDERLY_CAPTCHA_ENABLED=true' >> .env
grep -q '^ORDERLY_CORS_ALLOWED_ORIGINS=' .env || echo 'ORDERLY_CORS_ALLOWED_ORIGINS=https://orderly.yunhanxx.com' >> .env
grep -q '^ORDERLY_RUST_LOG=' .env || echo 'ORDERLY_RUST_LOG=info' >> .env
grep '^ORDERLY_' .env
```

- `ORDERLY_JWT_SECRET` 必填：为空时 `docker compose` 会在 `Deploy Global Config` 的语法校验阶段报错退出。
- 备份变量：若你的 `.env` 曾经显式写过 `BACKUP_PG_DBS` / `BACKUP_UPLOAD_VOLUMES`，
  需把 `yunhan_orderly` 与 `yunhan-orderly-upload` 追加进去（`grep -E '^BACKUP_' .env` 确认）；
  没写过则使用 `scripts/backup.sh` 的默认值，已包含 orderly。
- **初始口令校验**：演示系统默认关闭（`docker-compose.yml` 里 `ENFORCE_INITIAL_PASSWORD_CHANGE` 默认 `false`，`.env.example` 也是 `false`），
  **不用改密、也不用额外设置**；仅当服务器旧 `.env` 里显式写过 `ENFORCE_INITIAL_PASSWORD_CHANGE=true` 时，先改成 `false`（或删掉该行），
  否则 orderly-api 检测到 `admin/admin123` 未改会拒绝启动。

## 第 2 步：推送本仓库并跑 `Deploy Global Config`

本地提交推送后（本仓库 `main` 分支）：

到 GitHub → **Actions** → **Deploy Global Config** → **Run workflow**（分支 `main`）。
它会同步 `apps.conf`、`docker-compose.yml`、`nginx/conf.d/yunhan-orderly.conf`、
`scripts/ensure-pg-db.sh`、`scripts/install-ssl-helper.sh`、`scripts/setup-ssl.sh`、`initdb/` 等全局文件，
校验 compose 语法并 reload nginx；`yunhan-orderly` 尚未部署过会显示 `[SKIP]` 自检，属正常。

## 第 3 步：安装证书辅助脚本（存量服务器 root 一次性；新服务器已由 bootstrap 自动装好）

证书签发与 `/etc/nginx/conf.d/yunhan-orderly.conf` 符号链接现已全自动：
`Deploy yunhan-orderly` 在拉镜像前发现域名缺证书/站点链接时，会自动调用 root 辅助脚本完成签发与挂载
（也可在 Actions 手动跑 **Setup SSL** 一次性处理 apps.conf 中所有域名）。

前提是服务器已安装该辅助脚本（由 `bootstrap.sh` 安装，位置 `/usr/local/sbin/yunhan-setup-ssl`）。
**如果这台服务器是在本次改动之前初始化的**，以 root 执行一次（之后不再需要 root）：

```bash
# 服务器 · root · /opt/yunhan-deploy（确认第 2 步 Deploy Global Config 已同步新脚本）
ls -l /usr/local/sbin/yunhan-setup-ssl 2>/dev/null && echo "已安装，可跳过"
cd /opt/yunhan-deploy && bash scripts/install-ssl-helper.sh
```

> 预期输出 `==> 完成`，并把 `/usr/local/sbin/yunhan-setup-ssl` 与 sudoers 白名单写好。
> 安装后第 4 步的 Deploy 会自动输出 `==> 完成：orderly.yunhanxx.com（已挂载 ...）`，无需手工 `setup-ssl.sh`；
> 也可在 Actions 里运行一次 **Setup SSL** 验证（幂等，可重复点）。
> 临时手工备用命令（仅自动化不可用时，服务器 · root）：`cd /opt/yunhan-deploy && ./scripts/setup-ssl.sh orderly.yunhanxx.com`

## 第 4 步：部署 `Deploy yunhan-orderly`（Actions 手动触发）

GitHub → **Actions** → **Deploy yunhan-orderly** → **Run workflow**：

- `ref`：orderly 源码分支（默认 `main`，**留空直接 Run 也走 `main`**；需要试其他分支时再填 `test` / `dev` 或具体 commit）。
- 流程：
  1. 构建 `yunhan-orderly-api`、`yunhan-orderly-web` 并推送到 TCR（tag = 源码 commit 前 12 位）；
  2. `确保数据库存在`：调 `scripts/ensure-pg-db.sh "${ORDERLY_DB_NAME:-yunhan_orderly}"`（库不存在则创建空库）；
  3. `deploy.sh yunhan-orderly <tag>`：检查/自动签发证书并挂载 nginx → pull → `up -d orderly-api orderly-web` → 直连健康检查 → nginx reload → HTTPS 自检；
     `orderly-api` 第一次启动会自动跑迁移建表 + 种子，健康检查轮询 60s（首次建表/种子可能需要几秒）；
  4. `selfcheck.sh` 复核；任一步失败自动回滚（首次部署失败会停掉容器）；
  5. 结果推送企业微信。

> 首次部署如果 `ensure-pg-db.sh` 报「服务器缺少该脚本」：说明第 2 步 `Deploy Global Config` 没跑或失败，回去跑完再重试。
> 如果报 `CREATE DATABASE` 权限拒绝等：确认部署用户为 `deploy`，且 `yunhan-postgres` 在运行。

## 第 5 步：首次登录（演示环境保留默认口令，无需改密）

初始账号（种子数据，默认口令 `admin123`，本仓库为 Public，属公开信息）：

| 入口 | 账号 | 说明 |
|---|---|---|
| 租户端 https://orderly.yunhanxx.com | `admin` / `admin123` | 租户编码 `default`；另有 `demo` 演示账号（同口令） |
| 平台端 https://orderly.yunhanxx.com/platform/login | `sys_admin` / `admin123` | 平台运营账号 |

**演示系统直接用上述账号登录即可，不需要改密码，也不用改 `ENFORCE_INITIAL_PASSWORD_CHANGE`。**
最后一行 `.env` 保持 `ENFORCE_INITIAL_PASSWORD_CHANGE=false`（或不存在）即符合预期。

> 仅当这套系统以后要正式对外开放时：再登录改掉 `admin`、`demo`、`sys_admin` 的口令，把 `.env` 的
> `ENFORCE_INITIAL_PASSWORD_CHANGE` 改成 `true`，重跑一次 **Deploy yunhan-orderly** 验证严格校验通过。

## 第 6 步：验证

```bash
# 服务器 · deploy
docker ps --format '{{.Names}}\t{{.Status}}' | grep -E 'orderly|postgres|redis'
docker logs --tail 50 yunhan-orderly-api        # 应能看到迁移执行/完成日志
curl -fsS http://127.0.0.1:10084/api/health     # 经 web 反代到 backend /health，应返回 2xx JSON
curl -fsS https://orderly.yunhanxx.com/api/health

# 数据库确认（迁移版本与表）
docker exec yunhan-postgres psql -U yunhan -d yunhan_orderly -c 'select version, description from seaql_migrations order by version;'
```

页面验证：打开 https://orderly.yunhanxx.com → 登录（租户 `default`）→ 报价/订单等菜单可见。

## 演示数据：一键写入 / 一键清空 / 查看规模

刚部署完库里只有基础账号、角色与菜单，没有任何业务单据。演示数据由 **yunhan-orderly 仓库自己维护并随后端镜像发布**（生成器 `scripts/gen_orderly_demo_sql.py` → `backend/crates/yunhan-orderly/demo/*.sql` 编译期内嵌进二进制，命令 `/app/yunhan-api demo seed|clear|status`），本部署仓库不保存任何系统演示数据，也**不需要** `Deploy Global Config`。直接走 Actions 触发：

GitHub → Actions → **Orderly 演示数据** → Run workflow → 选择 `action`：

| action | 作用 |
|---|---|
| `seed`（默认） | 写入/刷新演示数据：先清旧演示数据再写入，可重复执行，不会累积 |
| `clear` | 一键清空全部演示数据，回到干净系统（基础账号、角色、菜单保留） |
| `status` | 只读查看当前演示数据规模（各表数量 + 订单状态分布） |

写入的数据（单据号统一 `DEMO-` 前缀，不占用 `biz_sequence`；日期相对执行当天生成，保证驾驶舱「本月」「临期交期」等卡片有数据）：

- 客户 6 / 联系人 9 / 产品 8 / 报价 7（覆盖草稿、待审批、已发送、已接受、已转订单、已拒绝）
- 订单 15（覆盖 10 待确认 ~ 80 已取消全部状态，含部分发货、已暂停、已取消、临近交期）
- 订单明细 31 / 发货单 9 / 发票 7 / 收款单 14（含 1 张待核销）/ 回款计划 19（待收、部分收款、已收清、已逾期）
- 对账单 2 / 期初应收 2 / 预警消息 5 / 审批实例 1（待老板审批）

说明与边界：

- 演示数据挂靠在 `DEMO-C001 ~ DEMO-C006` 客户与 `DEMO-P001 ~ DEMO-P008` 产品下；`clear` 会连同这些演示客户/产品/演示单据名下的业务记录（含演示过程中在页面上新增的订单、收款、跟进、对账等）一起删掉，但**不会动**其他客户、非演示订单以及系统账号/角色/菜单。
- `seed` 与 `clear` 都在单个事务内执行，失败整体回滚；`seed` 内部先执行与 `clear` 相同的清理再写入，所以可以随便反复点。
- 前置：**Deploy yunhan-orderly** 已部署包含 `demo` 子命令的镜像版本（即合并 orderly 演示数据提交之后重新构建的镜像；旧镜像里没有该子命令，workflow 会报错提示先升级）。workflow 实际执行的就是 deploy 用户经 SSH 调：
  `docker exec yunhan-orderly-api /app/yunhan-api demo <action>`（复用容器自身的 `DATABASE_URL`）。
- 服务器手动同样命令（deploy 用户）：`docker exec yunhan-orderly-api /app/yunhan-api demo seed|clear|status`。
- 演示数据仅支持 PostgreSQL（MySQL 会直接提示不支持）。
- 修改演示数据内容：在 yunhan-orderly 仓库编辑 `scripts/gen_orderly_demo_sql.py` → 运行 `python3 scripts/gen_orderly_demo_sql.py` 重新生成 `backend/crates/yunhan-orderly/demo/orderly-demo-*.sql`（CI 有 `--check` 门禁，也可本地 `--check` 校验）→ 提交推送后重跑 **Deploy yunhan-orderly** 构建镜像。

## 回滚与后续升级

- 回滚：Actions → **Rollback** → `app` 填 `yunhan-orderly`，`tag` 留空 = 回上一版本。
  注意**数据库不回滚**：迁移均为向前兼容设计，回滚镜像前请先确认旧版本兼容当前表结构；
  若本次发布包含破坏性变更，需先按 `Backup` 的备份恢复 `yunhan_orderly` 库。
- 后续有序升级：只需在 orderly 仓库合并代码后重新 Run **Deploy yunhan-orderly**；
  新增迁移会在容器启动时自动执行（`YUNHAN_DATABASE__AUTO_MIGRATE=true`），无需再手工导 SQL。
- 若需在发布前单独跑迁移（可选，排障用）：
  `docker exec yunhan-orderly-api /app/yunhan-api migrate`（需先停/绕过口令校验场景请谨慎，正常走部署即可）。

## 常见问题

| 现象 | 原因 / 处理 |
|---|---|
| `Deploy yunhan-orderly` 在「确保数据库存在」报缺少脚本 | 先跑 `Deploy Global Config` 同步 `scripts/ensure-pg-db.sh` |
| `Deploy Global Config` 校验 compose 报 `ORDERLY_JWT_SECRET missing` | 第 1 步没在服务器 `.env` 生成 `ORDERLY_JWT_SECRET`，补上后重跑 |
| 部署成功但页面 502 | 等容器 healthy；看 `docker logs yunhan-orderly-api`（迁移失败 / 口令校验 / 数据库连不上） |
| 部署在「检查域名证书与 nginx 站点挂载」失败 | 多为 DNS `orderly.yunhanxx.com` 未解析到本机 / 80 端口不通 / `.env` 的 `ACME_EMAIL` 无效；或辅助脚本未安装（服务器 root 执行 `bash scripts/install-ssl-helper.sh`） |
| 日志报「超级管理员仍在使用初始化脚本中的默认口令」 | 服务器 `.env` 显式设了 `ENFORCE_INITIAL_PASSWORD_CHANGE=true`；演示环境改成 `false`（或删掉该行）后重跑，无需改密 |
| 日志报 `password authentication failed` / 找不到库 | 检查 `.env` 的 `ORDERLY_DB_NAME` 与 `ensure-pg-db.sh` 是否一致；库是否已创建 |
| 4G 内存吃紧 / 想看实际水位 | 在服务器运行 `bash scripts/resource-report.sh`（容器占用与上限 + 宿主机内存/swap）；演示态 orderly-api 常驻约 40~90MB、容器硬顶 384MB，详见 `docs/服务器规划.md` 第 3 节 |
| 登录时提示租户不存在 / 需要租户编码 | 默认租户编码为 `default`（种子数据）；`resolve_mode=auto` 时未绑定域名的租户需手动输入 |
