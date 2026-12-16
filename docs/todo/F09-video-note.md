# F09 圆形视频（video_note）

> 关联：`docs/BACKLOG.md` F09。官方 Telegram Desktop 把 video note 渲染为**圆形气泡**
> （视频按圆裁剪、点击内联播放、播放时外圈环形进度、录制时圆环动画）。
> 现状：**完成渲染 + 点击播放，真机验收（合成数据）；解析未用真实数据验证**（2026-12-16）。

## 0 schema（TDLib 1.8.63）

```
messageVideoNote {
  video_note: {
    duration, waveform, length,              // length = 圆形直径（像素，通常 240/384）
    minithumbnail,
    thumbnail: { file },                     // 1.8.63 是 { file }，不是宽高对象
    video: { id, duration, dimensions: {width,height}, minithumbnail, thumbnail: { file } }
  },
  is_viewed, is_secret, is_muted?
}
```
写入侧：`inputMessageVideoNote { video_note: { video: inputFileLocal, duration, length }, ... }`。

## 1 本期范围

| 项 | 做 | 说明 |
|---|---|---|
| 圆形渲染 | ✅ 190×190 圆裁剪封面 + 居中播放钮 + 圆内时长胶囊 | 直径定值（官方 length 档约 200dp） |
| 时长角标 | ✅ 圆内右下 `0:12` 胶囊 | — |
| 时间/状态 | ✅ 圆下方右对齐 + 勾 | — |
| 封面预载 | ✅ `video.thumbnail` file 走 THUMBNAIL 优先下载，就绪后 `videoNoteTick` 重绘 | 缺封面时用 `minithumbnail` 直接显示 |
| 点击播放 | ⚠️ 拉起**全屏播放器**（复用既有 overlay） | 官方是圆内联播放，见 §4 |
| 录制入口 | ❌ | 需相机录制 + 圆形预览 + 手势取消，未做 |
| 播放中环形进度 | ❌ | 依赖内联播放 |
| 静音标记 | ❌ | 官方圆内展示静音图标 |

## 2 任务

- [x] 2.1 `core/VideoNoteModel.ets`：`VideoNoteModel.of(content)`（fileId/thumbFileId/mini/durationText/length/宽高）。
- [x] 2.2 `core/TdConstants.ets`：`DIMENSIONS`；`core/MessageContent.ets`：`isVideoNote(content)` + 三个公开只读 helper。
- [x] 2.3 `components/MessageBubble.ets`：`videoNote` 字段 + `videoNoteBubble()`/`noteSrc()`/`noteProgressText()`/`handleVideoNoteClick()` + `videoNoteTick` 重绘 + 封面预载。
- [x] 2.4 `components/ChatPanel.ets`：`kind === VIDEO && isVideoNote(content)` → 建 `videoNote` 模型，跳过普通视频字段填充（避免圆内又走 16:9 布局）。

## 3 验收

- [x] 3.1 圆形封面正确裁剪成圆 + 居中播放钮 + `0:12` 时长胶囊 + 右下时间/勾（截图）
- [x] 3.2 `devecocli build` 通过、脱敏扫描 CLEAN、提交
- [ ] 3.3 **真实 video_note 消息端到端**（收到/发送后圆形显示 + 点击播放）—— **未验证**：
     测试账号内无 video_note 消息，本机也无 ffmpeg 生成测试视频；圆形成像用临时合成模型验证（已验证后删除）。
- [ ] 3.4 播放行为 —— 未验证（同上，无可用视频文件）。

## 4 已知偏差与后续

- 播放是**全屏播放器**而非官方圆内联播放：内联需要一个圆形裁剪的 AVPlayer 输出面（XComponent 圆 mask），
  工作量独立，另立任务。
- 直径定值 190vp（官方按 `length` 与屏幕密度换算，常见约 200dp）；竖/横屏断点未做差异化。
- 无录制入口：官方从输入栏「按住录像」进入圆形录制（前后摄切换 + 松手上滑取消 + 圆环进度）。
- 未展示静音状态（`is_muted`）与已查看态环。
- `waveform`（录制时的音量波形）未使用。

## 5 复用的既有能力

- 全屏播放器：`ChatPanel.openVideoPlayer`（overlay 已由 F08 改为根 Stack 内条件渲染）。
- 下载/进度：`FileDownloadStore`（`isReady`/`getLocalPath`/`getProgress`/`downloadFile`）。
