# EPS Reservoir Local Deployment

本仓库只保存 EPS Local 的部署脚本和说明。运行资产统一放在一个固定的 GitHub Release：`eps-current`，更新时覆盖同名文件，不累计时间版本。

## GitHub 内容

```text
README.md
docs/
  release-plan.md
scripts/
  install-github.sh
  eps-github-common.sh
  publish-github.sh
  update-github.sh
```

`eps-current` Release 固定包含：

```text
eps-reservoir-local.jar
manifest.json
eps-env-macos-arm64.tar.gz
mysql-eps_reservoir_hotel_rotation-full.sql.gz
mysql-eps_reservoir_name_pool-full.sql.gz
```

其中 `manifest.json` 保存 Jar 的 SHA-256，供 Local 页面比较本机和 GitHub Jar。

## 数据边界

GitHub 只保存环境、Jar、酒店池和姓名池。以下数据不上传：

- `eps_local_config`
- `eps_reservoir_order_distribution`
- 每日任务、任务明细、执行结果和台账
- Redis 游标、锁、任务状态和机器心跳

游标和并发状态通过 Mix Bridge 使用线上 Redis；任务与台账保留在各台机器自己的 MySQL。

## 本机路径

```text
/opt/eps-reservoir/
  app/eps-reservoir-local/target/eps-reservoir-local.jar
  bin/
  config/github.env
  release/build/
  release/download/
  backup/
```

`config/github.env` 是机器私有文件，不进入 GitHub：

```bash
GITHUB_REPO=genius-programmer7/eps-reservior
GITHUB_TOKEN=你的 GitHub token
```

## 发布

```bash
/opt/eps-reservoir/bin/publish-github.sh --type app
/opt/eps-reservoir/bin/publish-github.sh --type env
/opt/eps-reservoir/bin/publish-github.sh --type pool-hotel
/opt/eps-reservoir/bin/publish-github.sh --type pool-name
```

这些命令都更新 `eps-current`，不会创建新版本。环境和池没有变化时只需发布 Jar。

## 更新

```bash
/opt/eps-reservoir/bin/update-github.sh --only app --restart
/opt/eps-reservoir/bin/update-github.sh --only env
/opt/eps-reservoir/bin/update-github.sh --only pool-hotel
/opt/eps-reservoir/bin/update-github.sh --only pool-name
```

## 新机器安装

当前环境包包含 macOS Apple Silicon（`arm64`）版 JDK 和 MySQL；Intel Mac（`x86_64`）不能直接使用该 Release。新机器还需要能访问 GitHub，并准备具有仓库内容读取权限的 Token。

```bash
git clone https://github.com/genius-programmer7/eps-reservior.git /tmp/eps-reservior

GITHUB_REPO=genius-programmer7/eps-reservior \
GITHUB_TOKEN=你的 GitHub token \
BRIDGE_BASE_URL=http://jproduct-service-mix-hd.vip.elong.com/rest/mix \
bash /tmp/eps-reservior/scripts/install-github.sh
```

`BRIDGE_BASE_URL` 应填写这台 Local 实际要桥接的 Mix 地址；线上/灰度均可，当前示例使用灰度。安装程序会下载 `eps-current` 环境包到 `/opt/eps-reservoir`，随后从仓库刷新最新版部署脚本，再安装 Jar、酒店池和姓名池。
