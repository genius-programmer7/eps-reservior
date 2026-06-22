# EPS Reservoir Local

EPS 蓄水池本地服务，包含任务生成、任务执行、页面展示、数据同步和 GitHub 分包发布能力。

## 目录定位

本机运行目录固定为：

```text
/opt/eps-reservoir/
  app/eps-reservoir-local/target/eps-reservoir-local.jar
  app/eps-reservoir-local/src/main/resources/application.yml
  app/eps-reservoir-local/src/main/resources/db/schema.sql
  bin/
    bootstrap-env.sh
    start-all.sh
    stop-all.sh
    status.sh
    sync-data.sh
    publish-github.sh
    update-github.sh
    install-github.sh
  config/
    eps_local_config.sql
    github.env              # 本机私有 token，不上传
  soft/
    jdk8
    redis
    mysql
  runtime/
    logs/
    mysql/
    redis/
  cache/downloads/
  release/build/
  backup/
```

## GitHub 分包策略

不再依赖一个巨大总包。GitHub 仓库只放脚本和说明，大文件都上传到 GitHub Release Assets。

```text
env 包：JDK / MySQL / Redis / bin / schema / application.yml，低频更新
app 包：eps-reservoir-local.jar，代码变更时更新
data 包：MySQL 表 dump + Redis 游标，高频更新
redis 包：只包含 Redis 游标，按需更新
```

MySQL 数据拆分：

```text
基础表，全量：
  eps_local_config
  eps_reservoir_name_pool
  eps_reservoir_hotel_rotation
  eps_reservoir_order_distribution

流水表，按天：
  eps_reservoir_daily_task
  eps_reservoir_task_detail
  eps_reservoir_task_execute_result
  simulate_book_order_ledger      # 本地表存在才导出
```

Redis 只导出这些业务游标：

```text
eps_reservoir_cursor:*
eps_reservoir_name_cursor
```

不会导出执行锁、心跳、临时 key。

## GitHub Token

需要上传或访问私有仓库时，在本机放：

```bash
mkdir -p /opt/eps-reservoir/config
cat > /opt/eps-reservoir/config/github.env <<'TOKEN_EOF'
GITHUB_REPO=genius-programmer7/eps-reservior
GITHUB_TOKEN=你的 GitHub token
TOKEN_EOF
chmod 600 /opt/eps-reservoir/config/github.env
```

这个文件不要提交，不要打进公开包。

## 发布到 GitHub

所有发布命令都从当前 `/opt/eps-reservoir` 读取运行环境和数据。

只生成本地产物，不上传：

```bash
DRY_RUN=1 /opt/eps-reservoir/bin/publish-github.sh --type data
```

上传 jar：

```bash
/opt/eps-reservoir/bin/publish-github.sh --type app
```

上传环境包：

```bash
/opt/eps-reservoir/bin/publish-github.sh --type env
```

上传基础表：

```bash
/opt/eps-reservoir/bin/publish-github.sh --type mysql-base
```

上传某一天流水表：

```bash
/opt/eps-reservoir/bin/publish-github.sh --type mysql-day --date 20260622
```

上传 Redis 游标：

```bash
/opt/eps-reservoir/bin/publish-github.sh --type redis
```

上传完整数据包，默认包含基础表、最近 3 天流水表、Redis 游标：

```bash
KEEP_DAYS=3 /opt/eps-reservoir/bin/publish-github.sh --type data
```

上传完整初始化所需资产，包含 env、jar、data：

```bash
KEEP_DAYS=3 /opt/eps-reservoir/bin/publish-github.sh --type all
```

本地产物会保留在：

```text
/opt/eps-reservoir/release/build/
```

## 从 GitHub 拉取更新

只更新 jar：

```bash
/opt/eps-reservoir/bin/update-github.sh --only app
/opt/eps-reservoir/bin/stop-all.sh
/opt/eps-reservoir/bin/start-all.sh
```

只更新 Redis 游标：

```bash
/opt/eps-reservoir/bin/update-github.sh --only redis
```

只更新基础表：

```bash
/opt/eps-reservoir/bin/update-github.sh --only mysql-base
```

只更新某天流水表：

```bash
/opt/eps-reservoir/bin/update-github.sh --only mysql-day --date 20260622
```

只更新某张表：

```bash
/opt/eps-reservoir/bin/update-github.sh --only mysql.eps_reservoir_name_pool
```

更新完整数据，不动环境和 jar：

```bash
/opt/eps-reservoir/bin/update-github.sh --profile data
```

指定固定版本：

```bash
APP_TAG=app-v20260622-1425 /opt/eps-reservoir/bin/update-github.sh --only app
DATA_TAG=data-v20260622-1425 /opt/eps-reservoir/bin/update-github.sh --profile data
```

导入默认是覆盖模式，会先备份再清空目标表。追加模式：

```bash
MODE=append /opt/eps-reservoir/bin/update-github.sh --profile data
```

备份目录：

```text
/opt/eps-reservoir/backup/app/
/opt/eps-reservoir/backup/mysql/
/opt/eps-reservoir/backup/redis/
```

## 新机器初始化

如果能直接访问 GitHub Release：

```bash
GITHUB_TOKEN=你的 token \
GITHUB_REPO=genius-programmer7/eps-reservior \
bash -c "$(curl -fsSL https://raw.githubusercontent.com/genius-programmer7/eps-reservior/main/scripts/install-github.sh)"
```

如果先 clone 了脚本仓库：

```bash
git clone https://github.com/genius-programmer7/eps-reservior.git /tmp/eps-reservior
GITHUB_TOKEN=你的 token bash /tmp/eps-reservior/scripts/install-github.sh
```

初始化会依次完成：

```text
1. 创建 /opt/eps-reservoir
2. 下载最新 env 包并解压
3. install-offline 初始化 MySQL / Redis / schema / 配置
4. 下载最新 jar
5. 下载最新 data 包并导入 MySQL + Redis 游标
6. 重启服务
```

页面地址：

```text
http://127.0.0.1:18080/web/eps/reservoir/dashboard
```

## 本地 bridge 同步备用方案

GitHub 数据包之外，仍保留原来的服务间同步能力：

```bash
PROGRESS=1 \
EPS_SYNC_TOKEN=eps-local-sync-token \
BATCH_SIZE=5000 \
CURL_MAX_TIME=60 \
/opt/eps-reservoir/bin/sync-data.sh \
http://dashboard2.mis.elong.com/proxy/10.147.17.78:9017/rest/mix
```

这条链路适合从线上/灰度 bridge 拉取实时数据；GitHub 包适合多机器共享、备份、回滚和初始化。

## 启停

```bash
/opt/eps-reservoir/bin/start-all.sh
/opt/eps-reservoir/bin/stop-all.sh
/opt/eps-reservoir/bin/status.sh
```
