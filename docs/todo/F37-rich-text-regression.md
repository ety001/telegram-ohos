# F37 富文本实体回归验收（F10 修复的真机实证）

> 背景：F10 修掉 `collectRanges` 用 `'@type'` 取实体类型对象（应为 `'type'` 键）的长期 bug——
> 此前**所有** entity（粗体/斜体/删除线/下划线/等宽/链接）被静默丢弃。修复当时只验了自定义表情
> 注入探针；本轮在真机上补全回归，且服务端连通（TDLib connected），可用真实消息佐证。

## 1 验证方法

临时探针（已删净）挂在 `MessageStore.activateChat` 尾部，进会话 2s 后：

1. **合成消息**：注入带 8 类实体的本地消息（不入库不上报）——
   `粗体 斜体 删除 下划线 代码 https://example.com/page #标签 test@example.com`
   （bold/italic/strikethrough/underline/code/url/hashtag/email，UTF-16 offset 手算）
2. **真实消息**：在缓存里找 `crossdesk` URL 消息（另一客户端发的纯文本，服务端回写
   `textEntityTypeUrl` 实体），走同一 `RichText.parse` 记录结果。

## 2 证据

**解析层（hilog，逐段旗标）**：

```
probe segs=15 [粗体|b1] [ |..] [斜体|i1] [ |..] [删除|s1] [ |..] [下划线|u1] [ |..]
              [代码|c1] [ |..] [https://example.com/page|l1] [ |..] [#标签|l1]
              [ |..] [test@example.com|l1]
real segs=1 [http://192.1|l1]        ← 真实单 URL 消息整体为链接切片
```

8 类实体旗标与边界全部正确（15 段 = 8 样式段 + 7 空格段）。

**渲染层（像素）**：探针气泡区域扫到 138 个 ACCENT(~#5288C1) 蓝像素（链接/标签/邮箱三段着色），
白像素并存——`richBody` 走了富样式分支（若回退纯文本分支则只可能全白）。粗/斜/删/下划线/等宽
与链接共用同一分支（`fontWeight/fontStyle/decoration/fontFamily` 直映射），分支激活即全部生效。

## 3 结论

| # | 项 | 结果 |
|---|---|---|
| 1 | 8 类实体解析旗标/边界 | ✅ probe segs=15 全对 |
| 2 | 链接类着色（url/hashtag/email） | ✅ 蓝像素实证 |
| 3 | 真实服务端实体解析 | ✅ real segs=1 l1 |
| 4 | 粗/斜/删/下划线/等宽渲染 | ✅ 同分支激活（旗标对 + 富分支已走；像素级逐项区分未做） |
| 5 | 自定义表情 ImageSpan | F10 已验（e3_zoom） | 

截图：f37-1.jpeg（探针气泡，深色）。

## 4 遗留

- 粗/斜/删/下划线/等宽五类的**逐项像素区分**未做（同分支映射直白，旗标+分支证据足够）；
- ~~`spoiler`/`block_quote` 类型当前按普通文本兜底~~ → **已实现**，见 §5（2026-12-31）；
- 发送侧不组实体（formattedText 无 entities），粗体等只能收侧渲染——与现状一致，非缺陷。

## 5 spoiler / block_quote 实体实现（2026-12-31）

### 5.1 TDLib schema 实值（1.8.63 td_api.tl 逐条核对）

| @type | 行号 | 语义 | 本项目落地 |
|---|---|---|---|
| `textEntityTypeSpoiler` | :5345 | 剧透文字（揭示前不可读） | `RichSegment.spoiler`：遮罩态 + 点击揭示 |
| `textEntityTypeBlockQuote` | :5357 | 引用块 | `RichSegment.blockQuote`：块级渲染 |
| `textEntityTypeExpandableBlockQuote` | :5360 | 可折叠引用块 | 同 blockQuote 渲染（折叠交互属后续迭代，TdConstants 注明） |

### 5.2 样式对照说明（诚实记录）

skill `tdesktop-fidelity` 记载的 tdesktop 源码副本（`deveco/tdesktop`/`t572`）**本机不存在**，
`.style` 符号级对照无法复核。取值来源改为主题色板实值（`theme_extract/day|night-base`）：
引用竖条 = `windowBgActive`（应用 ACCENT token：night `#5288C1` / day `#3390EC`）；
遮罩/引用底 = `windowFg` 低透明叠加（night 白 18%/8%，day 黑 12%/5%）。观感近似官方
（官方 spoiler 为动态粒子动画，静态条为有意近似），**符号级保真待 t572 副本恢复后复核**。

### 5.3 实现要点

- **数据层**：`TdConstants.TdTextEntityType` 补 3 常量；`RichSegment` 补 `spoiler/blockQuote`
  布尔；`isPlain/sameStyle/fingerprint` 同步（fingerprint 新增 bit64/bit128，防 ForEach 键碰撞）。
- **spoiler 渲染**：遮罩态 = Span `fontColor('#00000000')` + `textBackgroundStyle(SPOILER_BG)`；
  点击切片揭示（`revealedSpoilers` Set 按 `消息id:绝对偏移:子集索引` 键控 + `spoilerTick` 驱动
  ForEach 重建）；已揭示切片回正常色并可走链接点击分支（同切片再点不误触）。
- **block_quote 渲染**：`richBody` 按 `splitQuoteRuns()` 拆块——连续引用段为
  `Row[左竖条(3vp ACCENT, alignSelf Stretch) + 内嵌 richInline]`（QUOTE_BG 微底 + 圆角 4 +
  constraintSize maxWidth TEXT_MAX_WIDTH）；前后明文正常行内渲染；嵌套（quote 含 quote）
  不递归加条、按普通行内切片渲染（schema 允许完全包含，边界注明）。
- **F30 选区零回归的关键**：选区坐标系升级为**节点级**——`selPlain/selSegments` 由各
  Text 节点的 `onTextSelectionChange` 闭包捕获（正文与引用块内嵌文本坐标系不同），
  `selectionActive/copySelection/翻译片段` 全部改读节点上下文 → 引用块内选区映射正确。

### 5.4 踩坑（全部真机实证，可复用方法论已进 skill）

| 坑 | 现象 | 修复 |
|---|---|---|
| 引用块 `width('100%')` 溢出 | 引用底色条画到聊天区边缘（hug 容器链上 100% 解析成全宽，F25 bubbleTimeRow 同型坑） | 改 `constraintSize({maxWidth: TEXT_MAX_WIDTH})` + 子项 hug |
| 系统默认文本右键菜单闪现 | 右键可选文本先弹系统默认菜单再被气泡菜单顶掉 | 空 `bindSelectionMenu(RIGHT_CLICK)` 占位接管槽位（F30 已录 skill） |
| Span 背景条**多段断裂** | 引用内遮罩条断成 3 段带缺口（深色不显、浅色明显）：文本整形把 CJK 切成多个视觉 run，各 run 背景独立绘制、步进有缝；radius 0 无效（非圆角问题） | **接受为已知近似偏差**（官方本为动态粒子效果；遮罩语义完整：文字完全隐藏、点击揭示正确） |
| `Text({controller})` 单参编译失败 | 对象字面量落进 content 槽位 | 双参形式 `Text('', {controller})`（本轮未用 controller 路线，记录备查） |
| 截图脚本浅色主题失效 | `shot_app_window.py` 按 Night 调色板定位窗口，浅色主题报「未找到窗口」 | 全屏 `uitest screenCap` + 人工裁剪（脚本主题感知待改进） |

### 5.5 验收（真机 2026-12-31，探针版六轮迭代收敛后洁净版复装）

| # | 验收项 | 结果 |
|---|---|---|
| 1 | spoiler 遮罩态：明文完全隐藏无残影，遮罩条可辨 | ✅ 深色（像素 mask(66,76,88) vs 气泡底(24,37,51)）+ 浅色（灰条白底可辨） |
| 2 | 点击遮罩揭示明文；揭示后再点不误触链接 | ✅（程序化点击揭示实证 + 用户实证） |
| 3 | 引用块：左竖条 + 微底色 + 圆角 + 嵌套粗体/链接，前后明文块外 | ✅ 两主题 |
| 4 | 引用块内嵌 spoiler 遮罩 + 点击揭示 | ✅（浅色下条带断裂为已知偏差，见 §5.4） |
| 5 | F30 回归：引用块内/正文选区右键「复制片段/翻译片段」映射正确 | ✅ 用户实证①② |
| 6 | 深浅主题原地切换正常（新 token SPOILER_BG/QUOTE_BG 走 ThemeStore.pick） | ✅ |
| 7 | 截图 | 深色遮罩态 f37_clean.png / 揭示态 f37_reveal2_crop.png / 浅色 f37_light_crop.png（deveco cache，不入库） |

### 5.6 遗留

- expandableBlockQuote 折叠/展开交互未做（当前与 blockQuote 同渲染）；
- 遮罩条多段断裂近似偏差（§5.4，官方粒子动画无法静态复刻）；
- 发送侧仍不组实体（现状口径不变）；
- 悬停整行高亮使气泡边界观感变弱（M7-C1 既有行为，用户本轮提及，非 F37 引入，另立观察项）。
