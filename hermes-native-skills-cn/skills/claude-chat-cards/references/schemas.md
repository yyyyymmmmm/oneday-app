# 聊天卡片参数

以下示例用于组装 `oneday_post_card` 的参数。实际发送时用当次查询或用户提供的数据、新的卡片 ID 和真实链接。不要直接把示例或工具返回的 JSON 对象发给用户，只放入工具成功返回的 `fence` 字符串。

## 通用字段

| 字段 | 规则 |
| --- | --- |
| `id` | 必填字符串，1 至 128 个字符。同一段文字内重复的 ID 只保留第一张卡。 |
| `kind` | 必填，使用下文九种小写名称之一。 |
| `title` | 可选字符串。摘要卡优先显示这个顶层标题，省略时显示英文卡型名。建议使用简短中文，最多显示两行。 |
| `data` | 必填 JSON 对象。整张卡序列化后最多 64 KiB。对象内不得包含以 `javascript:` 或 `data:text/html` 开头的字符串。 |

除文件外，八种卡使用同一个摘要视图。插件只校验这八种卡的通用结构，发送前还要检查能显示的内容。

- 首选 `data.items` 数组。元素可以是非空字符串，也可以是对象。对象主文依次读取 `title`、`name`、`text` 中的第一个字符串，说明依次读取 `detail`、`subtitle`。两者以「 · 」分隔，最多展示前八条可识别内容。超过八条时分卡或改用正文。
- 有 `items` 数组时，其他字段不会自动补入摘要，即使数组为空。没有该数组时，视图按键名排序，展示 `data` 第一层的非空字符串和数字等简单值，跳过 `delivery_id`、`url` 和嵌套结构。不要让关键信息只存在于嵌套数组中。
- 只有 `data.url` 可显示「打开链接」按钮。使用完整的 `https://` 或 `http://` 链接。多条独立链接可放在正文，或每张卡配一个链接。不要把凭据或私密下载票据写进摘要。

## file · 文件交付

每个文件先调用一次 `oneday_deliver_file(path)`。收到 `delivered: true`、`sha256` 和 `file_name` 后再调用发卡工具。下面的 `result` 代表这次登记的真实返回值。

```text
oneday_post_card(
  id="file-" + result.sha256,
  kind="file",
  title=result.file_name,
  data={"delivery_id": result.sha256, "name": result.file_name}
)
```

`data.delivery_id` 使用登记返回的 64 位小写十六进制 SHA-256。插件检查格式，客户端再用它查找文件，实际可用性取决于服务器目录和访问权限。名称、下载及可用的预览操作来自文件记录。缺少工具或登记失败时不要编造 ID。

## list · 清单

```json
{
  "id": "example-list",
  "kind": "list",
  "title": "示例 · 出发前检查",
  "data": {
    "items": ["证件和车票", {"title": "充电设备", "detail": "充电器、数据线"}]
  }
}
```

`rows`、行内 `url` 和 `send_text` 不会生成逐行操作。要用户选一项时给项目编号，或使用可用的澄清工具。

## map · 地点和路线

```json
{
  "id": "example-map",
  "kind": "map",
  "title": "示例 · 集合路线",
  "data": {
    "items": [
      {"title": "第一站", "detail": "游客中心东门"},
      {"title": "第二站", "detail": "沿步道向北到观景台"}
    ],
    "url": "https://example.com/route"
  }
}
```

只用经过确认的地点、地址和路线。可在有实际地图链接时附上 `data.url`，没有就省略。客户端不会根据 `places`、`route` 或坐标绘制地图。

## schedule · 日程

```json
{
  "id": "example-schedule",
  "kind": "schedule",
  "title": "示例 · 12 月 1 日安排",
  "data": {
    "items": [
      {"title": "09:00–09:30", "detail": "团队例会 · 线上"},
      {"title": "14:00–15:00", "detail": "项目复盘 · 会议室 A"}
    ]
  }
}
```

将日期放在标题，按时间排序并写明必要的时区。`events` 不会生成时间轴，确认日程为空时直接回复「这一天暂无安排」。

## letter · 简报或短函

```json
{
  "id": "example-letter",
  "kind": "letter",
  "title": "示例 · 本周简报",
  "data": {
    "items": ["大家好，", "本周完成了第一轮试用。", "下周将整理反馈。", "项目组 · 12 月 1 日"]
  }
}
```

用数组顺序保留称呼、正文和落款。单独填写 `subject`、`body`、`signoff` 等字段只会按键名排列。

## image_pick · 图片候选说明

```json
{
  "id": "example-image",
  "kind": "image_pick",
  "title": "示例 · 封面候选",
  "data": {
    "items": [
      {"title": "1", "detail": "白底近景"},
      {"title": "2", "detail": "深色背景全景"}
    ]
  }
}
```

仅在用户能看到对应图片时请其按编号回复。图片通过可用的图片或文件交付方式单独提供。`image_urls` 和 `allow_multiple` 不会生成缩略图、多选控件或自动回复。

## product · 商品比选

```json
{
  "id": "example-product",
  "kind": "product",
  "title": "示例 · 保温杯比选",
  "data": {
    "items": [
      {"name": "轻便款", "detail": "350 mL · ¥99 · 甲店"},
      {"name": "大容量款", "detail": "600 mL · ¥139 · 乙店"}
    ]
  }
}
```

把查到的规格、币种、价格和商家写进 `detail`。项目里的 `price`、`spec`、`merchant`、`image_url` 不会自动显示。

## hotel · 酒店房型

```json
{
  "id": "example-hotel",
  "kind": "hotel",
  "title": "示例 · 湖畔酒店 · 12 月 1 日至 3 日",
  "data": {
    "items": [
      {"title": "大床房", "detail": "2 晚整段总价 ¥1280 · 不可取消"},
      {"title": "双床房", "detail": "2 晚整段总价 ¥1480 · 入住前一天可免费取消"}
    ]
  }
}
```

`rooms` 不会展开。注明入住日期、晚数、币种和已知的税费及取消条件。只有单晚报价时标明单晚，未经核实不要称为整段总价。

## flight · 航班比选

```json
{
  "id": "example-flight",
  "kind": "flight",
  "title": "示例 · 12 月 1 日 · 上海至北京",
  "data": {
    "items": [
      {"title": "示例航班 A", "detail": "08:00–10:25 · SHA 至 PEK · 直飞 · ¥680"},
      {"title": "示例航班 B", "detail": "13:30–15:50 · PVG 至 PKX · 直飞 · ¥720"}
    ]
  }
}
```

`flights` 不会展开。将真实航班号、起降机场和当地时间、跨日情况、中转及票价写进可见行。未核实的余票和价格不要填写。
