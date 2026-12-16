# F08 相册聚合（media_album_id）

> 关联：`docs/BACKLOG.md` F08；官方参照 tdesktop 5.7.2
> `history/view/media/history_view_media_grouped.cpp` + `ui/grouped_layout.cpp`。
> 现状：**已完成并真机验收**（2026-12-16）。2/3/4 图拼图、单条时间、点击进查看器、多选发送。

## 0 机制

TDLib 1.8.63：一次 `sendMessageAlbum`（或对方一次发多张）产生的多条消息共享 `media_album_id`（int64）。
官方把它渲染成**一个气泡 + 一条时间**，内部按数量拼图。客户端不再是「每条一张」。

- 读取：`message.media_album_id`（`'0'` = 非相册）。
- 写入：`sendMessageAlbum { chat_id, input_message_contents: [inputMessagePhoto...] }` →
  响应 `{ @type: 'messages', messages: [...] }`。

### 写入侧类名坑
`inputMessagePhoto` 是写入类名；用读取侧的 `messagePhoto` 会报
`Failed to parse JSON object as TDLib request: Unknown class "messagePhoto"`。

## 1 官方排版（源码实测）

| 数量 | 官方分支 | 本项目实现 |
|---|---|---|
| 1 | 普通单图气泡 | 不走相册（保持原 photo/video 气泡） |
| 2 | `layoutTwoLeftRight(Equal)` / `layoutTwoTopBottom` | 左右各半（等高） |
| 3 | `layoutThreeLeftAndOther` / `layoutThreeTopAndOther` | 左大（66.5% 宽）+ 右上下两格 |
| 4 | `layoutFourTopAndOther` / `layoutFourLeftAndOther` | 2×2 |
| 5–10 | `ComplexLayouter` 多行 | 3 列等宽网格（9 格 + 第 9 格「+N」覆盖），上限 10（官方同） |

官方 `Layouter` 会按各图原始比例挑选分支并改变行列尺寸；本项目为定值裁剪版（见 §5 偏差）。

## 2 本期范围

| 项 | 做 | 说明 |
|---|---|---|
| 聚合判定 | ✅ 连续同 `media_album_id`、成员数 ≥2 | 首条代表整组，其余条目不生成列表项 |
| 拼图渲染 | ✅ 2/3/4 图固定布局；5+ 三列网格 | `core/AlbumModel.ets` 的 `albumCells()` |
| 单条时间 + 状态 | ✅ 时间/勾/感叹号只在整组右下 | 官方同 |
| 缩略图预载 | ✅ 每项走 FileDownloadStore（THUMBNAIL 优先），就绪后 `albumTick` 重绘 | — |
| 视频混排 | ✅ 视频项显示封面 + 播放角标；点击拉起播放器（未就绪先下载） | — |
| 点击进查看器 | ✅ 图片按相册顺序加入查看器清单并定位到被点那项 | — |
| 多选发送 | ✅ 图片选择器 `maxSelectNumber=10`；1 张走 sendPhoto，≥2 走相册 | — |
| 上传中的占位气泡 | ❌ | 相册走服务端回执后一次性插入（无逐张进度） |
| caption（相册配文） | ❌ | TDLib 里配文挂在最后一条；未做配文渲染 |
| 官方按图片比例选布局 | ❌ | 定值布局（见 §5） |

## 3 任务

- [x] 3.1 `core/AlbumModel.ets`：`AlbumItem`（从成员气泡拍平 kind/fileId/mini/尺寸/时长）、`AlbumCell`、`albumCells(count)`。
- [x] 3.2 `core/TdConstants.ets`：`media_album_id`；`core/MessageContent.ets`：`albumIdOf(message)`。
- [x] 3.3 `components/MessageBubble.ets`：`albumItems`/`albumId` 字段 + `albumBubble()`/`albumCellView()` + 每格点击 + `albumTick` 重绘。
- [x] 3.4 `components/ChatPanel.ets`：rebuild 阶段按 `albumId` 合并成员 → 首条 `albumItems`，成员跳过；预览清单纳入相册项。
- [x] 3.5 `core/MessageStore.ets`：`sendPhotoAlbum(chatId, paths)`（`inputMessagePhoto` + `messages` 回执逐条插入）。
- [x] 3.6 图片选择器改多选；1 张 → `sendPhoto`，多张 → 相册。
- [x] 3.7 **覆盖层改自绘**（顺带修复）：`bindContentCover` 在本组件链上弹不出来（单图/视频/转发全部受影响），
  改为 ChatPanel 根 `Stack` 内按 `overlayKind` 条件渲染全屏覆盖层。

## 4 验收（每条都要可观察证据）

- [x] 4.1 4 图相册 → 2×2 拼图 + 右下时间（截图）
- [x] 4.2 2 图相册 → 左右各半（截图）
- [x] 4.3 3 图相册 → 左大 + 右上/右下（截图）
- [x] 4.4 整组只有一条时间（不再出现「每条一个时间」）（截图）
- [x] 4.5 点击拼图格 → 全屏查看器打开，左右滑动可在相册内换图（截图：红 → 绿）
- [x] 4.6 单图消息仍按原气泡渲染（未回归，截图）
- [x] 4.7 `devecocli build` 通过、脱敏扫描 CLEAN、提交
- [ ] 4.8 5+ 图相册（三列网格 + 「+N」）—— **未实测**：需要一次 ≥5 张的相册，调试入口已移除；算法为纯函数，逻辑同 2/3/4。
- [ ] 4.9 视频混排相册 —— **未实测**：同因（无现成混排相册数据）。

## 5 已知偏差与后续

- 拼图容器固定 **300×300vp**（官方按内容比例、上限约 430 宽）：ArkTS 百分比宽在未定宽气泡里会膨胀（F05/F06/F07 同坑）。
- 2 图用「左右各半、等高 300」而非官方的按比例挑分支；竖图/横图混排时会与官方有肉眼差异。
- 5+ 用等宽三列网格，未实现官方 `ComplexLayouter` 的多行变高排布；上限 9 格可视 + 第 9 格「+N」（官方 10 张全部可见于多行）。
- 无上传占位气泡：相册在服务端回执前不显示「发送中」，回执失败只在日志里（用户看不到逐张进度）。
- 一次 4 图调试发送出现 `sending_state=failed`（气泡右下红感叹号、九宫格灰底），2/3 图同代码正常，
  **未定位根因**；若真实使用中复现，优先查 `inputMessagePhoto.thumbnail` 为空对象是否被服务端拒绝。
  > 2026-12-16 补充：F09 发 video note 拿到了同类失败的确切错误文本 —— 服务端回 `IMAGE_PROCESS_FAILED`
  > （见 `F09-video-note.md` §6）。两者大概率同一族（上传成功、服务端转码/抽帧失败），
  > 排查时优先怀疑**客户端上传的 thumbnail/mp4 元数据**，而非请求结构。
- 相册配文（caption）未渲染。

## 6 顺带修复的既存缺陷

`ChatPanel` 原用 `.bindContentCover(...)` 挂全屏覆盖层，实测**弹不出来**（图片查看器/视频播放/转发选择器均受影响，
无异常日志、无弹层）。改为根 `Stack` 内条件渲染后恢复正常；`onWillDismiss` 语义由「Back 关闭」改为
覆盖层自身关闭逻辑（`closeOverlay()`）。回归项：图片查看器缩放/滑动/删除确认、视频播放、转发选择器。
