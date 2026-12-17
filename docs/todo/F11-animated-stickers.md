# F11 动画贴纸（tgs / webm）

## 1 事实（平台能力先查清，再决定怎么做）

| 格式 | 是什么 | 本平台能力 | 结论 |
|---|---|---|---|
| webp | 静态贴纸 | Image 直渲 | 已完成（历史实现） |
| **tgs** | gzip 压缩的 **Lottie JSON** | 无原生渲染；需 lottie 库 | ✅ 本次做完 |
| **webm** | Matroska 容器 + VP9 | **解封装不支持 webm**（官方支持清单只有 mp4/fmp4/mkv/ts/flv/ps/avi/3gp/m4v/wmv/rm…，无 webm），VP9 **解码器**有（API 23+） | ❌ 平台缺容器解析，需自研 EBML+送帧，暂不做 |

关键结论：**webm 卡在容器层而非编解码层**。要支持得自己解析 EBML 抽 VP9 帧再喂
`OH_VideoDecoder`，并自行渲染到 Canvas —— 属于独立大任务，不在本次范围。

另：ArkTS 的 `zlib.decompressFile` **只吃 zip**（实测 gzip 单文件报 900003
"source file is not in ZIP format"、传目录报 900002），tgs 的 gzip 必须自己解。

## 2 实现

1. **native `inflateGzip(path)`**（`waveform.cpp` 内）：
   `inflateInit2(&s, 15 + 16)` + 32KB 分块，返回 UTF-8 文本；CMake 链接 `z`。
2. **`core/TgsCache.ets`**：`inflateGzip` 包一层，按 fileId 进程内缓存 + 并发去重
   （同一贴纸只解一次；失败返回空串）。
3. **`components/TgsStickerView.ets`**：`Canvas` + `@ohos/lottie`（MIT，ohpm 依赖）
   `loadAnimation({container, renderer:'canvas', loop:true, autoplay:true, animationData})`；
   `aboutToDisappear` 必须 `destroy()`（列表滚动频繁创建，否则 CPU/内存泄漏）；
   失败回调 `onFailed` → 调用方回退静态缩略图。
   **加载只能在 `Canvas.onReady` 里做**：`aboutToAppear` 阶段上下文还没就绪，
   lottie 会立即 `destroy`（实测日志 `canvas uniqueId: undefined` → `animation destroyed with 0 fps`）。
4. `MessageBubble.stickerBubble`：`stickerFormat === tgs && 本体已下载 && 未失败` → TgsStickerView，
   否则沿用 缩略图/占位。`@State stickerTgsFailed` 承载失败回退。
5. 本体预载条件从「仅 webp」扩到「webp 或 tgs」（webm 仍不预载：下了也只能当缩略图）；
   点击兜底重拉同样放行 tgs。
6. `entry/oh-package.json5` 增依赖 `@ohos/lottie@3.0.0-rc.17`；`THIRD-PARTY-NOTICES` 增第 5 节（MIT）。

## 3 验收（合成 tgs，服务端贴纸集不可达）

造素材：手写 lottie JSON（圆角方块旋转）→ `gzip -9` → 292 字节 `.tgs`，
rawfile 打包、启动时落 cacheDir（`hdc file send` 推沙盒被拒）。

| # | 验收项 | 结果 |
|---|---|---|
| 1 | gzip 解压（native）| ✅ 日志 `tgs inflated: id=999999 json=688` |
| 2 | lottie 加载并绘制 | ✅ Canvas bounds 194×194px（120vp），画面出蓝色圆角方块 |
| 3 | 动画在跑（非静态帧） | ✅ 两帧截图旋转角不同（wh1 / wi1，md5 不同：4c4cbe… / 3c5c8c…） |
| 4 | 帧率 | ✅ lottie 自身日志：60 fps、jank 0~1（合成小动画） |
| 5 | 真实贴纸集端到端 | ⚠️ 本环境无网络拉贴纸集，未验 |
| 6 | webm 动画贴纸 | ❌ 平台无 webm 解封装，保持静态缩略图（见 §1） |

## 4 收尾：视口播放 + 角标（同日补做）

- `TgsStickerView` 增 `@Prop @Watch('onPlayingChanged') playing`：变化时 `item.play()/pause()`；
  `autoplay` 按挂载时的 `playing` 决定（滚出视口新建的贴纸不会白跑一帧）。
- `stickerBubble` 外包一层 `Column` + `.onVisibleAreaChange([0.0, 0.5], ...)`，
  `ratio > 0.2` 才算在视口内（`@State stickerTgsInViewport`）→ 列表滚动时自动暂停/续播。
- 「动效」角标改为 `!this.shouldPlayTgs()` 才挂——tgs 本体就绪并走动画时不显示。

### 验收（设置页临时探针 + 合成 tgs，验证后已删）

| # | 验收项 | 结果 |
|---|---|---|
| 1 | `onVisibleAreaChange` 挂载即回调 | ✅ `TgsProbe2: visible=true ratio=...` |
| 2 | 置 `playing=false` → lottie 暂停 | ✅ 日志 `animation pause: …, playing` → `animation is paused` |
| 3 | 暂停后画面冻结 | ✅ 间隔 2s 两帧 md5 完全相同（57efc54437） |
| 4 | 置 `playing=true` → 续播 | ✅ 两帧 md5 不同（ecc1ac… → dd7092…），与暂停帧也不同 |

## 5 遗留

- webm 动画贴纸：需自研 EBML 解析 + `OH_VideoDecoder(VP9)` + Surface/Canvas 送帧，独立任务。
- lottie 3.0.0-rc 版本；上游若出正式版需回归（API 面未变，替换依赖即可）。
- 未做「已有动画实例复用池」：大量贴纸同时出现在一屏时每个都独立 Canvas + taskpool 动画，
  内存/CPU 需真实贴纸集压测（服务端可达后再量化）。
