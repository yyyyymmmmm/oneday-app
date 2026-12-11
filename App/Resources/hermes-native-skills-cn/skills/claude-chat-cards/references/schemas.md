# 有天 卡片字段字典（按需查阅）

发卡：`oneday_post_card` 校验后返回 ```oneday-card 围栏，客户端复验渲染。非法 → 不渲卡。kind 白名单：file/list/map/schedule/letter/image_pick/product/hotel/flight。

## file（文件交付，两步缺一不可）
```json
{
  "delivery_id": "<oneday_deliver_file 返回的 sha256，64 位小写十六进制>",
  "name": "<oneday_deliver_file 返回的 file_name>"
}
```
- 顺序写死：① 先调 `oneday_deliver_file(path)` 把文件登记进插件 catalog（只登记＋进收件箱，气泡里什么都不显示）；② 再调 `oneday_post_card(id, kind="file", title=<file_name>, data={delivery_id: <①返回的 sha256>, name: <file_name>})`，把返回的围栏原样单独成段放进回复——用户看到的可下载文件卡（下载/预览/分享）只来自这张围栏卡。
- `delivery_id` 必填且必须是 ① 返回的 `sha256`（旧登记号 `dlv_`＋20 位十六进制也认）；缺了或写错，插件校验直接拒绝发卡。不要自己编 id、不要把文件路径填进 `delivery_id`。
- 禁止用 `MEDIA:` 行、裸文件路径、正文写「文件在 /opt/data/...」代替交付——客户端不解析这些写法，只会把原文露给用户。
- 一条回复交付多个文件：每个文件各走一遍 ①②，各一张 file 卡。

## list
```json
{
  "id": "可选",
  "title": "总标题",
  "rows": [
    {"kind": "plain", "title": "主标题", "subtitle": "副说明"},
    {"kind": "link", "title": "可点链接", "subtitle": "可选", "url": "https://..."},
    {"kind": "reply", "title": "按钮短标签", "send_text": "点选后发出的完整句子"}
  ]
}
```
- `rows` 非空；`link` 必须有 `url`；`reply` 的 `send_text` 缺省＝`title`。

## image_pick
```json
{
  "id": "可选",
  "image_urls": ["https://...", "https://..."],
  "allow_multiple": false
}
```
- 最多 4 张；回传 `Option N`（1-based）。


## schedule
```json
{
  "date": "2026-12-01",
  "title": "可选展示标题",
  "is_sample": false,
  "events": [
    {"start": "09:00", "end": "10:00", "title": "事项", "location": "地点"}
  ]
}
```
- 空 `events` 允许（客户端显示「这一天暂无安排」）；示例须 `is_sample: true` 或标题含「示例」。

## letter
```json
{
  "subject": "主题",
  "salutation": "称呼，",
  "body": "正文，可多段\\n换行",
  "signoff": "落款",
  "date": "2026-11-30",
  "briefing_id": "可选"
}
```
- `body` 必填非空。

## map
```json
{
  "places": [
    {"name": "地点名", "address": "完整地址", "lat": 31.23, "lng": 121.47, "rating": 4.5}
  ],
  "route": [{"lat": 31.23, "lng": 121.47}, {"lat": 31.24, "lng": 121.48}]
}
```
- `places` 非空；`lat`∈[-90,90]，`lng`∈[-180,180]；坐标须来自查询或用户给定。

## product
```json
{
  "items": [
    {
      "id": "sku或查询id",
      "name": "商品名",
      "image_url": "https://...",
      "price": "¥199",
      "merchant": "商家",
      "spec": "规格一行",
      "url": "https://购买或详情"
    }
  ]
}
```
- 也支持单商品扁平：`{"name":"...","price":"...","image_url":"..."}`。


## hotel
```json
{
  "hotel_id": "可选",
  "name": "酒店名",
  "image_url": "https://...",
  "rating": 4.6,
  "location": "区域/地址",
  "stay": "12-01 → 12-03 · 2晚",
  "rooms": [
    {
      "name": "大床房",
      "bed": "1.8m",
      "cancellation": "免费取消至入住前1天",
      "total_price": "¥1280"
    }
  ]
}
```
- `total_price` 为**整段住宿总价**（非单晚）。

## flight
```json
{
  "title": "上海 → 北京 · 12月1日",
  "flights": [
    {
      "airline": "东航",
      "flight_number": "MU5137",
      "depart_time": "08:00",
      "arrive_time": "10:25",
      "route": "SHA → PEK",
      "stops": "直飞",
      "price": "¥680",
      "seats_left": "可选"
    }
  ]
}
```


