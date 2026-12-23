# F25 气泡尾巴

## 1 事实（tdesktop 侧）

- style：`ui/chat/chat.style:388-395`
  `historyBubbleTailInLeft: icon {{ "bubble_tail", msgInBg }}`（出向用 `bubble_tail-flip_horizontal`）；
- 素材 `Telegram/Resources/icons/bubble_tail@2x.png`：**12×20 px**，但 alpha 全 255——
  它其实是**灰度蒙版**（0=透明 / 255=不透明），即尾巴轮廓不在 alpha 里而在明度里：

```
  0   0   0   0   0   0   0   0   0   0   0  22     ← 顶部只有最右 1px（贴气泡侧）
  …                                                 （对角线向左下展开）
  0   4 125 251 255 …                               ← 底部两行满宽
255 255 …                                          ← 满宽
```

  换算 vp（÷2）= **6×10 vp**；外缘是一条从底部左侧升到顶部右侧的弧，**最宽处在底部**。
- 绘制：`ui/chat/message_bubble.cpp` `paintTail()`，
  `tailShift = (w, h)`（左尾）或 `(0, h)`（右尾），即图片的**内下角对齐气泡的外下角**——
  尾巴整体在气泡外侧、且**不超出气泡底边**；同时该侧底角圆角归零（`Corner::Tail`）。

## 2 实现

- 素材改 **SVG**（`resources/rawfile/bubble_tail_in.svg` / `bubble_tail_out.svg`，viewBox 6×10），
  轮廓点直接从上面的蒙版逐行取（每 0.5vp 一个点），`Image(...).fillColor(气泡色)` 上色。
- 挂载：气泡内层 `Column` 的 `.overlay(this.tailOverlay(), { align: BottomStart/BottomEnd })`，
  图片自身 `.translate({ x: ±6 })` 外移 6vp；`if (this.tailVisible())` 包在 builder 内。
- `groupedRadius()` 沿用 `Tail` 语义：有尾巴时该侧底角 0。
- `tailVisible()`：组尾（`!groupedWithNext`）且 非 reactions、媒体类型 ∈ {NONE, DOCUMENT, VOICE, AUDIO}。

### 踩过的坑（三条，全部实测）

1. **Path 在 overlay 里被缩放**：`Path().width(9).height(18)` + 命令成 9×18，实际只画出约
   5×11 的残片（旧 `TAIL_RENDERED=false` 就是这么来的）→ 换 SVG Image 后尺寸精确（6vp≈10px）。
2. **`overlay` 的负 `offset` 不生效**：`offset:{x:-6}`（incoming 侧）完全画不出来（outgoing 的
   `+6` 正常）→ 改 `align` 定位 + 图片自身 `.translate({x:-6})`，两侧都正常。
   定位手段：整条尾巴临时 `fillColor('#FF0000')`，全屏扫红色像素聚类，一次就能看出画在哪、画没画。
3. **镜像方向**：outgoing 的图片左缘贴气泡，必须用 incoming 轮廓的**水平镜像**；
   照抄同一份路径会得到"尾巴浮在气泡右侧外挂"的效果。

## 3 验收（MateBook Pro，density 1.6125）

| # | 验收项 | 结果 |
|---|---|---|
| 1 | outgoing 组尾气泡：右下角方角 + 尾巴右伸 6vp、底边与气泡齐平 | ✅ ui1_out.png / ASCII：右缘 2579 恒定到 1622，尾巴 2579→2588（9px≈5.6vp） |
| 2 | incoming 组尾气泡：左下角方角 + 尾巴左伸 | ✅ ui1_in.png；红区实测 x 1253..1261、y 1444..1457（对齐气泡底 1459） |
| 3 | 组内非尾气泡不画尾、底角 12 | ✅ TailDbg 日志：`grpN=true → tail=false, bl=12` |
| 4 | 无 reactions / 非媒体气泡 | ✅ 逻辑同 3 |

## 4 遗留

- **媒体气泡（PHOTO/VIDEO）未加尾**：tdesktop 里图片气泡组尾也有尾巴；我们 `tailVisible()`
  暂未放行，需要先确认图片气泡的圆角/阴影路径。
- 尾巴颜色取纯色 `BUBBLE_OUT/IN`；将来若给气泡加渐变，尾巴要一起取渐变端点色。
- 尾巴上没有阴影（tdesktop 有 `msgShadow` 细阴影带）。

## 5 媒体尾巴（2026-12-22，cd3710b）

### 官方语义核实（tdesktop 源码，非"媒体都有尾"）

`Media::skipBubbleTail()`（history_view_photo.h:95 / history_view_media_grouped.h:84 /
history_view_gif.h:126）：

| 媒体形态 | 官方 | 我们 |
|---|---|---|
| 贴底无 caption 的 photo/video/gif（无评论钮） | 媒体角自圆（isRoundedInBubbleBottom）→ **无尾** | 保持无尾 ✓（原实现歪打正着） |
| **带 caption 的 photo/video**（媒体不贴底） | **有尾** | 补上 ✓ |
| 相册（photo/video，2-10 张） | Grid 模式（DetectMode：photo/video 恒 Grid）+ 无 caption 时 `computeNeedBubble`=false → **整组无气泡、无尾**；带 caption 才有泡+尾（t572 history_view_media_grouped.cpp:874/128） | 2-3 有尾、4+ 无尾（**有意偏差**，见下） |
| 文档相册（document 混排） | Column 模式 → 气泡+尾 | 我们无此形态 |
| 评论钮存在时 | 贴底也有尾 | 我们无评论钮 UI，按无钮处理 |

**相册尾巴是有意偏差，不是官方 caption-less 语义**（2026-12-23 复核纠正：早先写的
"官方 Collinear(2-3) 有尾" 不成立——官方源码没有 Collinear 模式，GroupedMedia 只有
Grid/Column 两态，photo/video 相册恒 Grid）。官方 caption-less 相册连气泡都没有；
我们的 albumBubble 恒为气泡（F08 设计：拼图 + 泡底时间行），取"最接近的官方形态 =
带 caption 相册（泡+尾）"，2-3 给尾、4+ 保持圆角无尾，视觉统一性权衡后落地。

### 实现

- `tailVisible()` 按上表放行；`mediaBubble()` 重构：captioned 时套气泡容器（bg + groupedRadius
  尾侧底角归零 + §8.1 投影），图片底角归零融入 caption 区，caption 下方加泡内时间行
  （bubbleTimeRow，官方 captioned 样式）；贴底裸图维持裸图+图上时间胶囊。
- 相册走既有 albumBubble 容器（bg+radius+shadow 已备），仅 tailVisible 放行。

### 验收（注入法，深浅两主题像素扫描）

测试数据：伪造 updateNewMessage（sizes 带虚高 fileId → 下载失败 → 灰底占位），间隔 700s
（>10min 分组阈值，排除 groupedWithNext 干扰——首测全同秒导致相册首条被分组抑制无尾，属
注入伪影非缺陷）。

| # | 项 | 深色 | 浅色 |
|---|---|---|---|
| 1 | out captioned 尾：右外扩 8-10px（≈6vp，2px 步进采样）| ✅ | ✅ 且尾色 #EFFDDE 系随主题 |
| 2 | in captioned 尾：左外扩 10px | ✅ | 同上 |
| 3 | collinear 相册尾 | ✅ 10px | ✅ |
| 4 | grid 相册无尾 | ✅ -2px 噪声 | ✅ |
| 5 | caption 文字浅色可读 | — | ✅ 最暗 #000000 |

### 两个坑

1. **`bubbleTimeRow` 自带 `.width('100%')`**（album/location 定宽容器专用）——放进 hug 容器
   会把气泡拉满全宽（color-bisect 上色定位：红=时间行全宽）。captioned 气泡容器必须
   `constraintSize(maxWidth = 图片宽)` 先定宽。
2. **注入伪造 photo 的 sizes 键名是 `photo.sizes`**（写成 photo_sizes 时 extractPhoto 返回
   null → 全落 mediaPlaceholderBubble——该 builder 丢弃 caption 是预存缺口，真图路径不受影响）。
