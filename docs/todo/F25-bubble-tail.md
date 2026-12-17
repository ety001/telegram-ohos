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
