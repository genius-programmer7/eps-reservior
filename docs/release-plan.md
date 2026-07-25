# EPS Local 发布方案

## 发布模型

- 仓库 `main`：保存当前部署脚本和说明。
- Release `eps-current`：保存当前可运行资产。
- 同类资产使用固定文件名，发布时覆盖，不保留多版本。

## Release 资产

| 资产 | 文件 | 落地位置 |
|---|---|---|
| Local 应用 | `eps-reservoir-local.jar` | `/opt/eps-reservoir/app/eps-reservoir-local/target/` |
| Jar 校验 | `manifest.json` | 仅供下载和页面 SHA 比较 |
| macOS 环境 | `eps-env-macos-arm64.tar.gz` | 解压到 `/opt/eps-reservoir` |
| 酒店池 | `mysql-eps_reservoir_hotel_rotation-full.sql.gz` | 本机 MySQL 对应表，全量替换 |
| 姓名池 | `mysql-eps_reservoir_name_pool-full.sql.gz` | 本机 MySQL 对应表，全量替换 |

## 不同步内容

- 机器私有配置 `eps_local_config`
- 产品分布中间表 `eps_reservoir_order_distribution`
- 任务、执行结果和台账
- Redis 游标和所有运行态 Key

## 更新原则

- Jar：下载前备份，替换后重启；启动失败时恢复旧 Jar。
- 酒店池、姓名池：导入前备份，随后清表并全量导入。
- 环境：只在环境确有变化或初始化新机器时下载。
- 部署脚本：以仓库 `main/scripts` 为准，不依赖环境包内的旧副本。
