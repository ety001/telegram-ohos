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
- `spoiler`/`block_quote` 类型当前按普通文本兜底（applyType default 分支），属功能缺口非回归项；
- 发送侧不组实体（formattedText 无 entities），粗体等只能收侧渲染——与现状一致，非缺陷。
