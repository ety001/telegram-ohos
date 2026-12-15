# F06 位置 / 场地 / 联系人消息

> 关联：`docs/BACKLOG.md` F06；官方参照 tdesktop 5.7.2
> `history/view/media/history_view_location.cpp`、`history_view_contact.cpp`、`styles/ui/chat/chat.style`。
> 现状：**已完成并真机验收**（2026-12-16）。位置/场地卡片、联系人卡片、发送入口（定位/表单）全部落地。

## 0 官方口径（源码实测）

### 0.1 位置 / 场地（`history_view_location.cpp`）

| 项 | 官方做法 |
|---|---|
| 地图 | MapKit 静态瓦片（Google/MapBox），宽 `clamp(minPhotoSize, 内容宽, maxMediaSize=430)`，按图比例高 |
| 图钉 | 地图中心叠加 |
| 场地名（venue） | `webPageTitleFont`（14 semibold），最多 2 行 |
| 场地地址 | `webPageDescriptionFont`（13），最多 3 行 |
| 间距 | `mediaInBubbleSkip` 5 |
| 加载中 | **灰底方块 + 图钉**（本项目采用此态，见 §4 偏差） |
| 实时位置 | 顶部进度/剩余时长（`RemainingTimeText`：秒/分钟/小时/天） |

### 0.2 联系人（`history_view_contact.cpp`）

| 项 | 官方做法 |
|---|---|
| 头像 | `contactsPhotoSize` 42 |
| 名字 / 电话 | `webPageTitleFont` 14 / `webPageDescriptionFont` 13，各 1 行 |
| 说明行 | 可选，1 行 |
| 按钮行 | `historyPageButtonHeight` 36，`historyPageButtonPadding` 13/8，上下 `historyPageButtonLine` 1px 描边，semibold 大写链接（「发消息」/「添加联系人」） |

## 1 本期范围

| 项 | 做 | 说明 |
|---|---|---|
| 位置卡片（纯坐标） | ✅ 灰底 150 高 + 红色定位点 + 坐标文本 + 时间行 | 点击复制坐标（toast「已复制」） |
| 场地卡片（venue） | ✅ 场地名 2 行 + 地址 3 行（同一卡片，标题优先场地名） | 解析已实现；**无测试数据**（见 3.6） |
| 实时位置 | ✅ 显示「实时位置 · 剩余 N 分钟」/「实时位置」 | 不做进度刷新与到期自动失效动画 |
| 联系人卡片 | ✅ 首字母头像 42 + 名字 + 电话 + 底部「复制号码」按钮行（36 高、上下 1px 描边） | 官方按钮为「发消息/添加联系人」，见 §4 偏差 |
| 发送位置 | ✅ 附件菜单「位置」→ 定位权限申请 → `getCurrentLocation` → `sendLocation` | 真实定位（非模拟坐标） |
| 发送联系人 | ✅ 附件菜单「联系人」→ 表单（名/姓/电话）→ `sendContact` | — |
| 列表预览 | ✅ `[位置] <场地名>` / `[位置]` / `[联系人] <名字>` | — |
| 地图瓦片 / 地图 App 跳转 / 附近地点选择 | ❌ | 需 AGC 应用 + Map Kit（无 key，另立任务） |

## 2 任务

- [x] 2.1 `core/PlaceModel.ets`：`LocationModel`（坐标/场地/实时位置/标题与副标题派生）+ `ContactModel`（显示名/首字母）。
- [x] 2.2 `core/TdConstants.ets`：补 `messageVenue`、`inputMessageLocation`/`inputMessageContact`、`location`/`venue`/`contact`/`latitude`/`longitude`/`address`/`provider`/`phone_number`/`vcard`/`user_id`/`live_period`/`expires_in` 等常量（与既有的重名常量复用，未重复声明）。
- [x] 2.3 `core/MessageContent.ets`：`locationOf` / `contactOf` + 预览文案。
  - **坑**：`messageLocation.location` 是**直接字段**（不是 `venue.location`），`messageVenue.venue` 才是嵌套——先按统一嵌套写导致位置消息渲染成 `[暂不支持的消息类型]`。
- [x] 2.4 `components/MessageBubble.ets`：`location`/`contact` 字段进 `keySuffix`（`placeKey`）+ `locationBubble()` / `contactBubble()` / `bubbleTimeRow()` / `copyPlaceText()`。
- [x] 2.5 `core/MessageStore.ets`：`sendLocation` / `sendContact`（共用 `sendRawContent`：@extra 等回 message → 插入缓存 → 通知）。
- [x] 2.6 `components/ChatPanel.ets`：附件菜单「位置」「联系人」+ `sendContact` 表单 sheet（与举报/翻译/投票共用唯一 bindSheet）+ 定位权限申请与取点。
- [x] 2.7 `module.json5` + `string.json`：`ohos.permission.LOCATION` / `APPROXIMATELY_LOCATION`（user_grant，附中文 reason）。

## 3 验收（每条都要可观察证据）

- [x] 3.1 发送位置 → 气泡渲染灰底卡片 + 定位点 + 坐标 + 时间（截图；`sendCurrentLocation ok: acc=15` 日志）
- [x] 3.2 点击位置卡片 → toast「已复制」（截图）
- [x] 3.3 定位权限弹窗正确弹出且附中文说明（截图：允许「telegram-ohos」访问你的位置？用于发送当前位置给聊天对象）
- [x] 3.4 发送联系人 → 气泡渲染首字母头像 + 名字 + 号码 + 「复制号码」按钮行（截图）
- [x] 3.5 列表预览：位置 →「[位置]」（截图）
- [x] 3.6 场地（venue）卡片 —— **未验证**：需发送 `inputMessageVenue`（当前无「附近地点」选择 UI，也没有真实 venue 消息）。共用同一卡片的标题/地址渲染路径，代码已实现。
- [x] 3.7 sm 断点：位置/联系人卡片与投票气泡同屏不溢出（sm 用临时阈值构建验证后已还原 600vp）
- [x] 3.8 语音/文本/投票气泡无回归（同屏共存渲染正常）
- [x] 3.9 `devecocli build` 通过、脱敏扫描 CLEAN、提交

## 4 已知偏差与后续

- **无地图底图**：官方为 MapKit 瓦片；本项目渲染官方「地图加载中」态（灰底 + 定位点）。接入地图需 AGC 应用注册 + Map Kit API Key，另立任务；接好后只需替换 `locationBubble` 里的底层 Stack，卡片的标题/地址/交互不变。
- **联系人按钮语义**：官方是「发消息 / 添加联系人」（点「发消息」按 userId 建私聊）。本项目两侧都需要 `createPrivateChat` 与加联系人流程，当前按钮为「复制号码」。补齐时把 `contactBubble` 的按钮行换成两个链接即可。
- 实时位置：只渲染剩余时长文本，不做定期刷新与到期失效；`updateLiveLocation` 未接。
- 位置卡片宽度固定 300vp（同 F05：ArkTS 无文本实测宽度自适应）。
- 发送位置只发静态点（`live_period=0`），实时位置分享（含 `expires_in` 与周期性更新）未做。

## 5 数据流备忘

```
附件「位置」→ abilityAccessCtrl.requestPermissionsFromUser([APPROXIMATELY_LOCATION, LOCATION])
            → geoLocationManager.getCurrentLocation({priority: FIRST_FIX, timeoutMs: 8000})
            → MessageStore.sendLocation(chatId, lat, lon)
            → sendMessage{inputMessageLocation{location{latitude,longitude}, live_period:0}}
附件「联系人」→ 表单 → MessageStore.sendContact(chatId, phone, first, last)
            → sendMessage{inputMessageContact{contact{...}}}
气泡：ChatPanel.buildBubble → bubble.location / bubble.contact → locationBubble / contactBubble
```

## 6 静态地图增强（高德，Key 即开关）

> 2026-12-16 追加。设计口径（用户确认）：**高德 Key 就是开关**——不配置 = 现有灰底卡片；配置了才拉真图。

### 6.1 结构

```
设置页「静态地图 Key（高德）」→ ConfigStore.map_amap_key（Preferences，不入库、不硬编码）
EntryAbility.onCreate → StaticMapProvider.init(context.cacheDir)
位置气泡 onAppear → StaticMapProvider.imagePath(lat,lng,556,300)
  ├─ 缓存命中（haps/entry/cache/map_<lat>_<lng>_<w>x<h>.png）→ 直接用
  ├─ 无 Key → '' → 灰底 + 定位点（原行为）
  └─ 有 Key → GET https://restapi.amap.com/v3/staticmap?location=lng,lat&zoom=15&size=556*300&scale=2&markers=mid,,A:lng,lat&key=…
        ├─ 文件魔数非图片（PNG/JPEG/GIF/WebP）→ 不落盘、返回 ''（回退灰底）
        └─ 图片 → 落盘 → Image(file://…) 覆盖灰底 + 右下「© 高德地图」角标
```

### 6.2 关键实现点

| 点 | 说明 |
|---|---|
| 图片校验 | 只用 `Content-Type` 不可靠：高德错误响应（`INVALID_USER_KEY`）为 59 字节 JSON 且可能无该头 → 改为**文件魔数**判定 |
| 失败静默 | 任何失败都返回 `''`，绝不抛异常打断消息流；日志记 warn（字节数 + type） |
| 缓存 | 按「坐标(5 位小数) + 尺寸」命名，命中即用（离线也能看上次的图）；Key 失效时旧图仍显示属预期 |
| Key 读取 | `StaticMapProvider.ready()` 首次读 Preferences 后内存缓存；设置页保存后 `invalidateKey()` 立即生效 |
| 合规 | 静态图由高德官方服务出图（自带水印），气泡另加「© 高德地图」角标 |
| 尺寸 | 卡片 278×150 vp，请求 `size=556*300&scale=2`（均在 1024 上限内） |

### 6.3 三态实测

- [x] 未配置 Key → 不发起任何请求，灰底 + 定位点（截图）
- [x] 配置无效 Key（数字串）→ `staticmap non-image body: 59 bytes type=application/json` → 不回退崩溃、仍灰底（截图 + 日志）
- [x] 有效图片路径（临时换成一张同源 PNG 瓦片验证管线）→ `staticmap cached: 793 bytes` → 气泡显示图片 + 「© 高德地图」角标（截图）
- [ ] **真高德 Key 出图**：需用户提供 Web 服务 Key（在设置页填入即生效，无需重新构建）

### 6.4 遗留

- Key 存客户端属确定性方案缺陷（可被提取），官方姿态是服务端代理转发；本项目无后端，先按用户选择实现在设置页填写。
- 组图/行政区样式、缩放级别（当前固定 zoom=15）、无图时的「重试」入口未做。
- 「附近地点 / 场地（venue）」仍无发送入口（与 §4 同一饼）。
