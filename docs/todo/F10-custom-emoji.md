# F10 自定义表情（行内贴纸）

## 1 契约

- 文本实体 `textEntityTypeCustomEmoji{ custom_emoji_id:int64 }` 覆盖若干 UTF-16 code unit，
  被覆盖的字符是**降级字符**（普通 emoji），没有贴纸时显示它就对了；
- `getCustomEmojiStickers{custom_emoji_ids:int64[]}` → `stickers[]`（sticker 对象：
  `custom_emoji_id` / `format{webp|tgs|webm}` / `sticker:file` / `thumbnail:file`）。

## 2 顺带修掉一个**长期潜伏的真 bug**（比 F10 本身更重要）

`RichText.collectRanges()` 用 `entity[TdField.TYPE]` 取实体类型对象，而 `TdField.TYPE` 是
**判别串 `'@type'`**；`textEntity{offset,length,type}` 的类型对象键是 **`'type'`**。
于是：

- 所有 entity 都被 `asRecord(null) → continue` **静默丢弃**；
- 后果：粗体/斜体/删除线/等宽/`textUrl` 链接**从未生效过**（一直是"纯文本 + 自动识别"在撑），
  自定义表情自然也不可能出现。之前没人发现，是因为界面"看起来还行"。

修法：加 `TdField.ENTITY_TYPE = 'type'`（并在常量注释里写明别与 `'@type'` 混用），
`collectRanges` 改读它。**这一处修完，富文本全链路才真正打通。**

另修：`RichSegment.sameStyle()` 少了 `emojiId` 比较 → 自定义表情片段会被并入相邻纯文本、
样式丢失；`isPlain()` 也要把 `emojiId` 计入。

## 3 实现

| 文件 | 职责 |
|---|---|
| `core/RichText.ets` | 解析 `custom_emoji_id` → `RichSegment.emojiId`；`sameStyle/isPlain/fingerprint` 都带上它 |
| `core/CustomEmojiStore.ets` | id → 贴纸：`getCustomEmojiStickers` 批量查（一次最多 50 个 id）、按 `format` 决定「本体直渲 / 退到缩略图」、下载走 `FileDownloadStore`、就绪通知 |
| `components/MessageBubble.ets` | `aboutToAppear` 收集本消息（正文 + caption）的 emojiId 批量 ensure；观察者 `emojiRev` 触发重建；`richBody` 里有图用 `ImageSpan(uri)`（1.1×行高、垂直居中），没图保留原字符 |

tgs/webm 自定义表情：`Text` 里嵌不了 `Canvas`，**行内只能显静态缩略图**（官方是播放动画）。

## 4 验收（本地探针：注入带 entity 的消息 + 本地图当贴纸）

注入文案：`表情测试 ⭐ 尾巴`，实体覆盖 `⭐`（offset=5,length=1）指向 `custom_emoji_id=12345`，
并把一张本地 png 作为 12345 的图源（`hdc` 推沙盒被拒，仍走 rawfile→filesDir）。

| # | 验收项 | 结果 |
|---|---|---|
| 1 | entity 能被解析（修复前 ranges=0） | ✅ 修复后 `bubble segs=3 ids=1` |
| 2 | 有图 → 行内画图替换降级字符 | ✅ e3_zoom.png：`表情测试 [图] 尾巴`，图与文字基线居中 |
| 3 | 无图 → 保留降级字符（不能整段消失） | ✅ 探针第一版（`imageUri` 返回空）时字符仍在 |
| 4 | 多个 emoji / 与加粗混排 | ⚠️ 未测（无真实自定义表情消息） |
| 5 | 真实贴纸集（tgs/webm 动画） | ⚠️ 无网络，未验；逻辑上退化为缩略图 |

## 5 遗留

- **真实自定义表情未验**：需要账号里有带 custom emoji 的消息（Premium 表情包）；
- tgs/webm 行内不播放动画（`ImageSpan` 只能静态）——官方是动画，属平台能力差；
- 未做「表情包信息」菜单项（官方由 CustomEmoji 实体驱动）；
- 未对 `getCustomEmojiStickers` 结果做本地持久化（重启后重新查一次）。
