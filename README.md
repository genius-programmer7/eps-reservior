# EPS Reservoir Release

EPS 蓄水池本地运行包、数据包和同步脚本的发布目录。

## 目录

```text
jproduct/eps-reservior/
  README.md
  manifests/
    manifest-latest.json
  scripts/
    update.sh
    backup-local.sh
    restore-data.sh
    compare-data.sh
  docs/
    release-plan.md
  packages/
    .gitkeep
  checksums/
    .gitkeep
```

## 存放原则

- GitHub 仓库只放脚本、manifest、说明和校验文件。
- 大文件不直接进 Git 仓库，比如 jar、MySQL dump、Redis dump、离线环境总包。
- 大文件放 GitHub Release 或腾讯 COS，manifest 只记录下载地址和 sha256。
- 机器私有配置不要全量覆盖，比如 bridge 地址、本机端口、实例名。

## 推荐组件

```text
app.jar
env.offline
mysql.name_pool
mysql.hotel_rotation
mysql.daily_task
mysql.task_detail
mysql.execute_result
mysql.ledger
mysql.config
redis.cursor
```

## 示例命令

```bash
# 初始化全量包
./scripts/update.sh --profile init

# 只更新 jar
./scripts/update.sh --only app.jar

# 只更新 Redis 游标
./scripts/update.sh --only redis.cursor

# 只更新姓名池
./scripts/update.sh --only mysql.name_pool
```

