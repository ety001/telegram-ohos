# F34 代码质量清扫（2026-12 第 4 轮）

目的：把 F25/F29/F11/F33 攒下的近似项与脚手架残留统一盘一遍，只做**有据可依**的改动。

## 1 扫了什么

| 检查项 | 方法 | 结论 |
|---|---|---|
| TODO/FIXME/HACK 残留 | 正则扫 `ets` + `cpp` | 只剩 1 条且是**过期注释**（`TAIL_RENDERED` 仍写着"Path 裁剪问题未解决"）→ 已改 |
| 定时器清理 | 统计 `setInterval/setTimeout` 与 `clear*` | `MediaOverlays`（poll 500ms + surface 兜底 300ms）、`VoiceNoteRecorder`（tick 1s）都有对应清理 ✓ |
| magic number 散落 | 扫 `430 / 464 / 377` | `msgMaxWidth 430` 散在 6 处 → 收敛到 `ChatMetrics.MSG_MAX_WIDTH` / `MSG_TEXT_MAX_WIDTH` |
| 缓存容量 | 看 `TgsCache` | 贴纸 JSON 进程内缓存**无上限** → 加 60 条 LRU 淘汰（Map 插入序，超限丢最旧，再进视口重解压） |
| 测量缓存键 | 看 `textInline()` | 键只有 `text.length + timeText` → 同长度不同文本（编辑后长度不变）会命中脏值 → 键加首末字符码 |
| 空/零尺寸守卫 | 看 `TgsStickerView.load()` | 无路径/零尺寸也会建 Canvas + taskpool 动画 → 入口直接 `onFailed()` |
| `.then` 漏 catch | 粗扫 400 字符窗口 | 命中多但多为**窗口太短**的误报（后续确实有 catch），不做批量改动；逐个改风险大于收益 |

## 2 改了什么

1. `ChatMetrics.MSG_MAX_WIDTH = 430` / `MSG_TEXT_MAX_WIDTH = 408`，`MessageBubble` 内 6 处 `maxWidth: 430`
   与 clamp 边界全部改为引用（顺带修掉过期注释）；
2. `TgsCache`：`MAX_JSON_ENTRIES = 60` 简易 LRU；
3. `textInline()` 缓存键加 `charCodeAt(0)+charCodeAt(len-1)`；
4. `TgsStickerView.load()` 入口守卫（fileId/路径/尺寸任一缺失即失败）。

## 3 验收

- `devecocli build` 通过；真机回归（会话列表 / 气泡尾巴 / 胶囊日期条 / 短消息时间同行 /
  失败媒体占位）与改动前一致（截图 ziaf.png）；
- LRU 与守卫属于容量/异常路径，当前语料（无贴纸集、无大贴纸列表）无法触发，
  **仅代码级验证**，等贴纸集可达后需实测内存曲线。

## 4 仍然开着的事（按价值排序）

1. **webm 动画贴纸**：需自研 EBML 解析 + `OH_VideoDecoder(VP9)` + 送帧渲染（独立任务）；
2. **文本气泡"时间浮在末行"**：ArkUI 不提供行分割信息，目前长文本多一行高度（F33 §5）；
3. **发送按钮 44×46 / 输入区 padding 9**：缺 tdesktop 实拍参考，未动；
4. **lottie 实例池**：大量贴纸同屏时每个独立 Canvas + taskpool，需真实贴纸集压测再决定；
5. **服务消息多行侧边形态**（`SideStyle::Inverted`）：需三行以上的真实长服务消息才有意义。
