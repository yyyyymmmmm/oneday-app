# OneDay 后端验收清单（原装 + 插件形态）

2026-12-12 四期清仓重写：旧补丁形态验收记录已随补丁整删退役
（git 历史保留），本表只记现行形态的验收状态与待验项。

## 已验收

- [x] 补丁集清零：`backend/patches/` 整删，产品面进插件、
  平台面改上游原生；全仓补丁引用 grep 零命中（冻结历史标注除外）。
- [x] 插件装入真实实例：manifest/doctor 零警告，context 能力串
  实返，产品面路由（memory/device/cards/feed/ideas/activity/
  files/avatar/analytics/push 登记）实通。
- [x] compose 改官方镜像 `nousresearch/hermes-agent:v1.0.2`
  双服务 + 插件只读挂载；自建镜像与单容器 dashboard 跑法整删。
- [x] canonical 发送 exactly-once 真实例实证（同 submission_id
  只跑一轮）；ready 帧判 authority。
- [x] 标记族删除：新消息只发围栏卡，旧历史标记降级纯文本。
- [x] 插件/relay 单测绿（本机跑，数见各期报告）。

## 待验（不冒充已通）

- [ ] 原装 v1.0.2 实例升级后 context/路由/ready 帧复验
  （NAS 无生产实例，备份先行、回滚路径写明后执行）。
- [ ] 真机 APNs 送达与锁屏可达（sealed relay 线上实证）。
- [ ] 真机设备工具后台挂起→前台续跑、忙时三模式、停止三场景。
- [ ] 两套真实容器首启/卷重建/反代路由与跨实例隔离复验。
- [ ] 实体设备覆盖升级、切号、离线重连、旧记忆迁移。
- [ ] 外部 OAuth 真实撤销、Box 桌面接管实操。

验收环境：NAS 无生产实例（随便测口径）、本机单测、Mac 模拟器
定向测试。账密不入文档与报告。
