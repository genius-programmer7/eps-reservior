# EPS 蓄水池发布/同步方案

## 目标

- jar、MySQL、Redis 游标、配置支持按组件更新。
- 新机器支持一键初始化。
- 旧机器支持只更新 jar、只更新 Redis 游标、只更新单表。
- 线上、灰度、本地支持细粒度数据对比。

## 存储建议

- GitHub：脚本、manifest、文档、版本说明。
- GitHub Release：小型 jar 或备份附件。
- 腾讯 COS：环境总包、MySQL dump、Redis dump、完整数据包。

## 不建议同步的 Redis Key

```text
eps_reservoir_service_heartbeat:*
eps_reservoir_service_heartbeat_index
eps_reservoir_executor_owner
```

这些属于运行态。服务启动后重新上报心跳、重新抢 owner 更干净。

## 建议同步的 Redis Key

```text
eps_reservoir_cursor:*
eps_reservoir_name_cursor
```

## 更新策略

- `app.jar`: 停 Java，替换 jar，启动 Java。
- `mysql.*`: 先备份，再按组件导入。
- `mysql.config`: 默认 merge，不覆盖机器私有配置。
- `redis.cursor`: 只替换游标 key。

