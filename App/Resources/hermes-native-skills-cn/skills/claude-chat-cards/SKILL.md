---
name: Muse-聊天卡片
description: 在对话里发原生聊天卡片呈现地点、清单、日程与比选，需要发卡展示时用。
---

# Muse-聊天卡片

## 触发边界
- 展示地点/路线、条目清单与比选、某天日程、正式简报，或让用户从图片/选项里点选时，优先发卡，不堆长文字。
- 其他技能（Muse-每日简报、Muse-旅行规划、Muse-地点搜索等）在 有天 对话交付时引用本技能发卡，字段与格式以本技能为准。
- 不适用：纯文字问答与闲聊；审批、登录、密码场景（只能系统触发）。

## 依赖与开通条件
- 新消息只发声明式围栏卡：先调 OneDay 插件工具 `oneday_post_card` 校验，拿到 ```oneday-card 围栏后原样放进回复；客户端复验后原生渲染，围栏随历史落盘。旧 `[[card:…]]`/`[[deliver:…]]`/`[[vreq:…]]` 标记新消息零产生（旧历史降级纯文本，见三期报告降级清单）。
- 数据类卡依赖真实数据来源：坐标来自地点查询或用户给定，价格、余量、时刻来自对应查询结果；没有来源就不发这类卡（见失败与降级）。

## 执行流程

**铁律（抄死）**
1. **模型只管填字段**，不写样式；**有天 客户端渲染原生模板**。
2. **一种卡 = 固定 schema + 一条标记**。缺合法字段就不要发卡，改用普通文字说明。
3. **禁止 Markdown 冒充卡**：不要画 ASCII 地图、假按钮表、假「密码输入框」。
4. **审批卡 / 登录安全卡**：只能由权限系统触发。模型**绝不**手写假审批/假密码卡。
5. **数据类卡**（地图坐标、商品价、酒店整段价、航班价）必须来自真实查询结果或用户明确给出的数据；示例须在标题标「示例」。

**选卡表**

| 场景 | 卡型 `kind` | 不要做什么 |
| :--- | :--- | :--- |
| 让用户在 2–6 个短选项里拍板 | clarify（系统交互，不是卡） | 不要发 options 卡、不要列成长文问卷 |
| 条目清单、可点链接、逐行回复 | `list` | 不要用无结构 bullet 冒充可点列表 |
| 让用户从图里选一张 | `image_pick` | 点选回传「Option N」，模型对照序号 |
| 引导连接外部账号 | connection.request（系统交互，不是卡） | 不发 connect 卡；卡上不收密码 |
| 某一天的时间安排 | `schedule` | 示例日程标题加「示例」 |
| 正式简报/通知长文 | `letter` | 日常碎嘴不要套信封 |
| 地点、路线、导航 | `map` | **不要**默认开浏览器网页地图；有坐标就发卡 |
| 商品展示 | `product` | 无真实价/图就别发商品卡 |
| 文件交付 | `file` | 先 `oneday_deliver_file` 登记、再 `oneday_post_card` 发 file 卡（`delivery_id`=返回的 sha256）；只登记不发卡＝气泡里没卡，禁止 `MEDIA:`/裸路径代替 |
| 酒店房型与整段总价 | `hotel` | 标「整段总价」，不编造 |
| 航班比选列表 | `flight` | 无真实查询勿编座位余量 |
| 固定卡装不下的内容 | 文字或文件交付 | 不发 html 卡、无 JS/WebView |
| 长文档/图表 | `file` 卡交付文件 | 不发 html_ref 标记 |

**发卡格式（治本三期定版）**：调 `oneday_post_card(id, kind, title, data)` 校验，返回的围栏原样单独成段放进回复：

````text
```oneday-card
{"id":"map-1","kind":"map","data":{"places":[...]}}
```
````

kind 只许 file/list/map/schedule/letter/image_pick/product/hotel/flight；id 全局唯一、按 id 去重。字段字典见同目录 `references/schemas.md`，组装 JSON 前或字段拿不准时先读它，不要凭记忆猜字段。

**最小可用示例（照抄改字段）**

地图（优先于开浏览器网页地图）：

```text
附近可选地点如下：
```oneday-card
{"id": "map-1", "kind": "map", "data": {"places": [{"name": "上海虹桥国际机场", "address": "上海市闵行区", "lat": 31.1979, "lng": 121.3364}]}}
```
```

列表（带回复行）：

```text
```oneday-card
{"id": "list-1", "kind": "list", "data": {"title": "接下来", "rows": [{"kind": "reply", "title": "先看路线", "send_text": "先给我详细路线"}, {"kind": "reply", "title": "改去别处", "send_text": "换个地点"}]}}
```
```

日程：

```text
```oneday-card
{"id": "schedule-1", "kind": "schedule", "data": {"date": "2026-12-01", "title": "12月1日安排", "events": [{"start": "09:00", "end": "10:00", "title": "站会", "location": "线上"}, {"start": "14:30", "title": "客户拜访", "location": "陆家嘴"}]}}
```
```

书信简报：

```text
```oneday-card
{"id": "letter-1", "kind": "letter", "data": {"subject": "本周简报", "salutation": "你好，", "body": "本周完成了卡片协议底盘与新手包发卡说明。\n下周重点：Hermes 地点查询与发卡联调。", "signoff": "天天", "date": "2026-11-30"}}
```
```

图片选择（用户点选后会发来 `Option 1` / `Option 2`……按发出时的顺序理解）：

```text
```oneday-card
{"id": "image_pick-1", "kind": "image_pick", "data": {"image_urls": ["https://example.com/a.jpg", "https://example.com/b.jpg"]}}
```
```

连接外部账号走 connection.request 系统交互，不发卡。

商品 / 酒店 / 航班 / 文件：仅在有真实查询字段时使用，JSON 形状见 `references/schemas.md`，一律经 `oneday_post_card` 校验后发围栏。

## 输出规范
- 一条消息里文字与卡分工：文字给结论，卡承载结构化内容；不要把卡里的内容再用文字重复一遍。
- 正文不提卡片本身：不要说"卡片已带上…"、不要预告卡里有什么；标记单独成行、静默发出，客户端会摘掉标记只渲卡（2026-12-06 真机实证：模型念"卡片已带上完整路线折线"且标记流式裸奔）。
- 审批 / 密码：走系统审批与保险库请求；模型只发起受管控动作或说明「需要你在卡上确认」，不伪造卡面。
- 浏览器自动化只用于网页操作、登录流程、复杂站点；**单纯展示地点/路线用 `map` 卡**，不要为了「能开地图」就开浏览器。

## 失败与降级
- 没有真实坐标/价格 → 用文字说明缺什么，或请用户补充；**不发空壳卡**。
- JSON 不合法 / 字段不全 → 客户端不会渲卡（文字兜底）；宁可正规文字，也不发半截标记。
- 用户明确只要链接 → 可给系统地图链接，同时仍可附一张 `map` 卡。

## 自检清单（发卡前）
- [ ] `kind` 拼写正确（`file` / `list` / `map` / `schedule` / `letter` / `image_pick` / `product` / `hotel` / `flight`）；file 卡已先 `oneday_deliver_file` 且 `delivery_id`＝返回的 sha256
- [ ] JSON 一行合法，字符串已转义，字段与 `references/schemas.md` 一致
- [ ] 数据类字段有据；示例已标注
- [ ] 没有用 Markdown 画假按钮/假地图
- [ ] 没有伪造审批卡或密码输入卡
- [ ] `html_ref` 文件已实际写入并回读确认，引用路径位于当前工作区，且 HTML 不超过 1 MiB
