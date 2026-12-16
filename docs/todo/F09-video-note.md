# F09 圆形视频（video_note）

> 关联：`docs/BACKLOG.md` F09。官方 Telegram Desktop 把 video note 渲染为**圆形气泡**
> （视频按圆裁剪、点击内联播放、播放时外圈环形进度、录制时圆环动画）。
> 现状：**渲染 + 播放 + 彩色封面端到端验收通过；发送侧在 TDLib 1.8.63 上被服务端
> `IMAGE_PROCESS_FAILED` 拒绝（未定位，见 §6）**（2026-12-16）。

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
写入侧（1.8.63 实测，**与读取侧不同构**）：

```
inputMessageVideoNote {
  video_note: inputFileLocal,        // ← InputFile，不是对象
  thumbnail?: inputThumbnail,        // 可选；给了就用它当封面，否则服务端自己抽帧
  duration, length                    // length = 直径像素
}
```

- **不存在 `inputVideoNote` 类**（发 `{@type:'inputVideoNote'}` 报 `Unknown class "inputVideoNote"`；
  `libtdjson.so` 里 `strings` 也搜不到该类名，只有 `inputMessageVideoNote` / `inputThumbnail not specified`）。
- 文件字段名必须是 `video_note`：写成 `video` 会被忽略 → 报 **`InputFile is not specified`**（此坑试错 4 次）。
- `thumbnail` 里传空 path 的 `inputFileLocal` 同样报 `InputFile is not specified`；不需要封面就整个字段别给。
- 传自己的 `thumbnail` 会用你的图当封面（本次传透明 PNG → 圆形显示纯黑，据此确认封面确实用了上传图）。

## 1 本期范围

| 项 | 做 | 说明 |
|---|---|---|
| 圆形渲染 | ✅ 190×190 圆裁剪封面 + 居中播放钮 + 圆内时长胶囊 | 直径定值（官方 length 档约 200dp） |
| 时长角标 | ✅ 圆内**左下** `0:12` 胶囊（对齐官方） | 初版误放右下，2026-12-16 修正 |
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

- [x] 3.1 圆形封面正确裁剪成圆 + 居中播放钮 + 圆内左下 `0:12` 时长胶囊 + 圆下时间/勾（截图 `vn2c/vn4/vn8`）
- [x] 3.2 `devecocli build` 通过、脱敏扫描 CLEAN、提交
- [x] 3.3 **真实 video_note 消息端到端**：`MessageStore.sendVideoNote` 真机发送成功
     （`inputMessageVideoNote{video_note:inputFileLocal,duration,length}`）→ 消息以 190vp 圆形渲染 →
     封面 `video.thumbnail` 下载完成（`file ready`）并绘制 → 圆下时间/勾正常。
     截图：`vn4.png`、`vn8c.png`（截图目录内）。
- [x] 3.4 播放行为：点击圆形气泡打开全屏播放器（overlay 标题「圆形视频」+ 关闭按钮 + 进度条），
     截图 `vn5.png`。播放区显示黑色是因所测视频首帧本身接近全黑（把下载下来的封面缩略图拉出来看，
     64×64 像素值 `(2,2,2)`，确属素材问题，非渲染缺陷）。
- [x] 3.5 **彩色封面渲染**（ffmpeg 修好后用 `testsrc2` 彩条 240×240 复验）：
     圆裁剪正确、彩条填满圆、播放钮居中、`0:02` 胶囊在圆内左下、圆下时间/状态正常。
     截图 `e1c.png` / `g1c.png`。

## 3.5 验证素材说明（环境坑）

- `harmonybrew` 装的 ffmpeg 9.1 当前**不可用**：`libavcodec` 硬依赖 `libx265.so.217`（x265 4.3 ABI），
  而 Cellar 里只剩 4.4（`libx265.so.224`），`symbol x265_api_get_217 not found`。
  4.3 的 `libx265.a` 是内嵌归档且汇编对象非 PIC，无法就地重建 `.so`。
  → 需要 `brew install x265@4.3`（或与 ffmpeg 9.1 匹配的 x265）才能自造测试视频。
- 本次验证改用两份现成素材：Homebrew 测试 fixture `test.mp4`（1.8KB）+ 沙盒里此前下载的真实 mp4。
- 调试入口（临时菜单项 / 进会话自动发送 / rawfile 落地）**已在验证后全部删除**，只保留
  `MessageStore.sendVideoNote(chatId, path, thumbPath, duration, length)` 作为 API（供后续录制流程复用）。

## 6 未解决：发送被服务端拒绝 `IMAGE_PROCESS_FAILED`

ffmpeg 修好后（见 §7）用标准 H.264 方形短视频发圆形视频，消息停在"发送中"（时钟图标），
最终 `updateMessageSendFailed`，`message.sending_state.error.message` = **`IMAGE_PROCESS_FAILED`**。

已试组合（全部失败，现象一致）：

| 素材 | 音轨 | 自带封面 | 结果 |
|---|---|---|---|
| 240×240 / 2s / 49KB（libx264 baseline） | 无 | 无 | 卡在发送中 → 失败 |
| 240×240 / 2s / 48KB | AAC 32k | 64×64 png（声明 40×40） | 失败 |
| 同上 | AAC 32k | 40×40 png（声明 40×40，尺寸一致） | 失败 |
| 240×240 / 3s / 71KB | 无 | 无 | 失败 |

对照：Homebrew 测试 fixture（1.8KB，`testsrc` 级素材）与沙盒内既有的真实 mp4 曾成功显示 ✓，
说明调用链（`inputMessageVideoNote{video_note,thumbnail,duration,length}`）是正确的，
问题出在**服务端对这批 mp4 的处理**（封面抽帧失败）。

与 F08 相册那次 `sending_state=failed` 同族，均属"上传成功、服务端转码/抽帧失败"，待专项排查。
可能方向：TDLib 1.8.63 对 video note 的本地预处理（是否要求客户端补齐 thumbnail / 转封装）、
或该 DC 对 h264 profile 的挑剔。**渲染与播放不受此影响**。

## 7 环境修复记录（ffmpeg）

`harmonybrew` 的 ffmpeg 9.1 起不来的两层原因：

1. `libavcodec` 硬依赖 `libx265.so.217`（x265 4.3 ABI），而 Cellar 只升级到了 4.4（`so.224`）；
   → 从 bottle 服务器取回 4.3 的库（`.../bottles/x265-4.3.arm64_ohos.bottle.tar.gz`），
     解出 `lib/libx265.so.217` 放进 `Cellar/x265/4.3/lib/`，并在 `$HOMEBREW_PREFIX/lib` 建同名软链。
2. 系统里**没有 `libc++_shared.so`**，x265/vmaf/vpx 等 C++ 库全部加载失败；
   → 用 brew 自己 toolchain 里的那份（`Cellar/llvm/<ver>/lib/aarch64-linux-ohos/libc++_shared.so`）
     拷到 `$HOMEBREW_PREFIX/lib`。**不要用 OHOS SDK 的那份**（libc++ ABI 不同，会让 brew 的 llvm 工具链整体崩掉）。

差异：`brew upgrade llvm` 会改变 libc++ 版本，届时最干净的做法是 `brew reinstall -s ffmpeg` 对着 x265 4.4 源码重编。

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
