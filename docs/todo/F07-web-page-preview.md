# F07 网页链接预览（link_preview 卡片）

> 关联：`docs/BACKLOG.md` F07；官方参照 tdesktop 5.7.2
> `history/view/media/history_view_web_page.cpp` + `ui/chat/chat.style` 的 `webPage*` 段。
> 现状：**已完成并真机验收**（2026-12-16）。大图卡 / 小图卡 / 纯文字卡渲染 + 点击打开链接。

## 0 schema 实况（重要，与文档记忆不同）

TDLib **1.8.63 的字段名是 `link_preview`**（对象类名 `linkPreview`），不是旧版的 `web_page`。
先按 `web_page` 写解析 → 卡片永远不出现；打日志看到真实结构后改正：

```
messageText {
  text: formattedText,
  link_preview: {
    @type: "linkPreview",
    url, display_url, site_name, title, author,
    description: formattedText,              ← 不是字符串
    type: { @type: "linkPreviewTypePhoto",
            photo: { minithumbnail, sizes: [
              { type: "m", photo: file{id}, width: 320, height: 160 },
              { type: "x", photo: file{id}, width: 800, height: 400 },
              { type: "y", photo: file{id}, width: 1200, height: 600 } ] } },
    has_large_media: true, show_large_media: true,
    show_media_above_description, show_above_text, instant_view_version
  }
}
```

## 1 官方排版（源码实测）

| 项 | 官方 |
|---|---|
| 文字块 | 站点名（大写，链接色 `coloredTextPalette`）→ 标题 `semiboldTextStyle` 2 行 → 描述 `defaultTextStyle` 3 行 |
| 小图模式 | 缩略图在**右侧**（`inner.left() + paintw - pw`），文字在左；间距 `webPagePhotoDelta` 8；缩略边长 ≈ `max(_pixw, lineHeight)`（约 80） |
| 大图模式 | `show_large_media` 且 `has_large_media` → 图在文字**上方**满宽 |
| 与正文间距 | `mediaInBubbleSkip` 5 |

## 2 本期范围

| 项 | 做 | 说明 |
|---|---|---|
| 小图卡片 | ✅ 文字左 + 80×80 缩略右 + 8 间距 | 缩略取 `sizes` 的 `m` 档，退化取最小档 |
| 大图卡片 | ✅ 140 高满宽图（Cover）+ 下方文字 | 大图取 `y` > `x` > 最大档 |
| 纯文字卡片 | ✅ 无图时只渲染文字块 | — |
| 站点名 | ✅ 大写 + 链接色（出向 `LINK_OUT` / 入向 `LINK_IN`） | 对齐官方 upper + coloredTextPalette |
| 缩略图下载 | ✅ 复用 FileDownloadStore（THUMBNAIL 低优预载，完成即刷新） | 未就绪显示灰底占位块 |
| 点击卡片 | ✅ 打开原链接（复用既有 `openExternalLink`） | 与正文链接同一路径 |
| Instant View / 图集 / 视频嵌入卡 | ❌ | 另立任务（`linkPreviewTypeEmbedded*` 一律按普通卡处理） |
| 发送时选择「显示/隐藏预览」 | ❌ | 依赖 link_preview_options UI |

## 3 任务

- [x] 3.1 `core/WebPageModel.ets`：`WebPageModel`（url/displayUrl/siteName/title/description/thumbFileId/bigFileId/hasLargeMedia/showLargeMedia + `hasText`/`largeLayout`/`hostText`）。
- [x] 3.2 `core/TdConstants.ets`：`link_preview`、`site_name`、`display_url`、`description`、`author`、`has_large_media`、`show_large_media`、`sizes`（复用既有 `small`/`big`/`photo`/`type`）。
- [x] 3.3 `core/MessageContent.ets`：`webPageOf(message)` + `pickPreviewSizes`（m 档缩略 / y>x>最大档大图）+ 兼容旧 `web_page` 字段。
- [x] 3.4 `components/MessageBubble.ets`：`webPage` 字段进 `keySuffix`（`webPageKey`）、`webPageCard()` / `webPageTextBlock()`、FileDownloadStore 订阅与预载、文本气泡内正文下方插入卡片。
- [x] 3.5 `components/ChatPanel.ets`：`bubble.webPage = MessageContent.webPageOf(message)`。

## 4 验收（每条都要可观察证据）

- [x] 4.1 发送 GitHub 链接 → 大图卡（OG 图 + `GITHUB` + 标题 2 行 + 描述 + 时间）（截图）
- [x] 4.2 发送维基链接 → 小图卡（文字左 + 80×80 缩略右 + `WIKIPEDIA` 链接色）（截图）
- [x] 4.3 站点名大写 + 链接色（截图对比修改前后）
- [x] 4.4 sm 断点：两种卡片均不溢出（sm 用临时阈值构建验证后已还原 600vp）
- [x] 4.5 位置/投票/联系人/语音/文本气泡无回归（同屏共存）
- [x] 4.6 `devecocli build` 通过、脱敏扫描 CLEAN、提交
- [ ] 4.7 点击卡片打开浏览器 —— **未单独实测**：走的是正文链接同一个 `openExternalLink`（该路径此前已验证）；单独点卡片会切到系统浏览器窗口，未再复测。

## 5 已知偏差与后续

- 卡片宽度固定 **280vp**（官方按内容宽，上限 430）：ArkTS 百分比宽在未定宽气泡里会膨胀到窗口宽（F05/F06 同坑）。
- 大图高度固定 140（官方按原图比例）：要按比例需回到「实测图片尺寸后重算」，与气泡自适应宽度同一问题。
- 官方还画站点 favicon/图标（`cache->icon` 颜色档）；本项目只做文字，无 favicon 拉取。
- 无预览的站点（如 `example.com`）TDLib 不返回 `link_preview`，消息只有链接文本——与服务端行为一致，不是缺陷。
- Instant View（`instant_view_version > 0`）未实现入口。
- 统计口径：`linkPreviewTypeEmbedded*`（YouTube 视频/音乐等）当前按普通卡渲染（用其 photo sizes），无内嵌播放。
