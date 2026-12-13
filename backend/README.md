# 有天 · Hodie 的 Hermes 后端

聊天通过 Hermes Dashboard 登录，并使用 Session Authority 管理会话。已有 Hermes 实例可以先验证聊天，再按[部署说明](../docs/deploy.md)在「设置 → 部署中心」安装可选功能。个人签名构建无需部署 APNs 中继。

## 使用仓库的 Compose 配置

[compose.yaml](compose.yaml) 指定官方镜像、端口和只读挂载。为每个实例选择独立的 Compose 项目名、端口、数据卷、登录凭据与代理路由。启动前在部署环境提供以下变量。

| 变量 | 用途 |
| --- | --- |
| `INSTANCE_LOGIN`、`INSTANCE_PASSWORD` | Dashboard 登录账号和密码 |
| `INSTANCE_SESSION_SECRET` | 每个实例独立生成并持久保存的会话签名密钥，同一实例的 Dashboard 与 Gateway 共用 |
| `INSTANCE_DASHBOARD_PORT` | 宿主机回环端口，映射到容器的 9119 |
| `INSTANCE_GATEWAY_PORT` | 宿主机回环端口，映射到容器的 8642 |

从仓库根目录运行以下命令，以 `hodie-demo` 为实例名示例。避免把真实密码、密钥写入仓库、部署提示词或会话记录。

```sh
docker compose -p hodie-demo -f backend/compose.yaml up -d
docker compose -p hodie-demo -f backend/compose.yaml ps -a
```

`plugin-init` 以一次性任务运行，启用 `oneday` 和 `basic` 并通过标准输入设置登录密码。任务成功退出后 Gateway 与 Dashboard 依次启动。再次执行初始化时也会使用当前环境中的账号和密码。

Compose 只将端口绑定在 `127.0.0.1`。单独配置 HTTPS 反向代理，将 `/auth/` 和 `/api/` 路由到同一 Dashboard，透传 Cookie、WebSocket 升级与子协议头。按[握手说明](../docs/spec/01-ws-connection-handshake.md)验证取票和会话连接。

## 挂载与升级

实例数据卷挂载到 `/opt/data`。宿主机的 [plugin/oneday](../plugin/oneday/) 只读挂载到 `/opt/data/plugins/oneday`，SOUL 模板和三个基础技能也来自宿主机的只读目录。此配置直接使用工作区源码。多个实例若使用同一份源码，更新前需核对所有受影响的实例。

升级前备份数据卷，记录镜像与挂载源版本。由部署人员更新宿主机文件并在会话空闲时重建或重启相关服务。客户端不能覆盖只读挂载。恢复步骤见[回退手册](../docs/release-rollback-runbook.md)。

## 核对安装

1. 主聊和旁聊分别创建或恢复会话，发送不同内容，断线重连后按[聊天契约](../docs/chat-turn-contract.md)核对回执与历史。
2. 检查 `GET /api/plugins/oneday/context` 的能力声明和 `GET /api/plugins/oneday/status` 的插件版本、设备协议与当前进程的工具注册结果。Dashboard 和 Gateway 分进程运行时，另查实际会话中的工具列表。
3. 按[接口清单](../docs/API-SURFACE.md)和[后端验收](TASKS.md)核对启用的功能。需要远程推送时另行配置[中继](PUSH.md)。
