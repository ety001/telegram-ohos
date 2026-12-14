---
name: arkui-shape-icons
description: "Use when drawing custom icons/vector shapes in ArkTS-ArkUI (.ets) — Path, Shape, Circle, Rect, border, or any hand-drawn glyph — and especially when a shape renders wrong: too small, clipped, offset, or squeezed inside a Stack/Row. Covers which primitives render predictably, the Shape+viewPort fix for paths, the custom-component centering trap, and the measure-mask-compare loop used to verify pixel geometry against a reference."
---

# ArkUI 手绘图标：哪些画法稳、画歪了怎么查

在 ArkUI 里手绘图标有一类反复踩的坑：**`Path` 在 `Stack`/`Row` 里会被缩放、裁剪或错位**，
声明的 `width/height` 与命令坐标对不上，9×18 的轮廓画出来只剩 5×11 的残片。
本工程的麦克风支架、气泡尾巴、顶栏图标都栽过同一个坑。结论先行：

> 描边/填充图形优先用 `Rect` / `Circle` / `border` 拼合；
> 必须用路径时，一律放进 `Shape()+Path()` 并显式给 `viewPort`。

## 一、稳定画法清单

| 需求 | 稳的做法 | 不要用 |
| --- | --- | --- |
| 圆环、实心点 | `Circle().fillOpacity(0).stroke()` / `.fill()` | — |
| 圆角矩形、胶囊 | `Rect().radius()` | — |
| 方点眼、竖杆 | 小 `Rect().radius(小值)` | 用 `Path` 画方块 |
| U 形 / 括号 / 托架 | `Row().border({width:{left,right,bottom}, radius:{bottomLeft,bottomRight}})` | `Path` 画弧 |
| 任意路径 | `Shape(){ Path().commands(...) }.viewPort({x,y,width,height})` | 裸 `Path()` + `translate()` |
| 倾斜摆放 | 对整块 `.rotate({angle})`，坐标仍按正放写 | 在命令里手算旋转 |

`viewPort` 是关键：它把命令坐标按声明的虚拟画布归一化，渲染尺寸可预测；裸 `Path`
没有这个锚点，实际尺寸会随父容器/`translate` 变化，肉眼极小但仍能"看起来像"。

## 二、自定义组件居中的坑

非正方内部的图标（如 18×24 的麦克风）**不能**直接 `MicIcon().width(44).height(44)`——
自定义组件内部 `Stack` 的固有尺寸非正方时，外层设 44×44 会把它按起始角摆放，
图标整体偏移（本工程实测左移 13vp）。正确写法是包一层居中容器：

```ts
Column() { MicIcon({ iconSize: 20 }) }
  .width(44).height(44)
  .justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
```

## 三、画歪了怎么查（别靠眼睛）

1. 抓应用窗口（用 `ohos-app-screenshot` skill 的 `scripts/shot_app_window.py`）；
2. 把目标区域按调色板阈值转成 ASCII 掩码，直接看像素结构：

```python
from PIL import Image
im = Image.open('shot.png').convert('RGB'); px = im.load()
x0, x1, y0, y1 = 1960, 2000, 1240, 1300      # 目标区域（px）
for y in range(y0, y1):
    print('%4d '%y + ''.join('#' if sum(px[x,y])>170 else '.' for x in range(x0,x1+1)))
```

3. 同时量**墨迹包围盒**（ink bbox）而不是组件矩形——组件 44×44 但墨迹可能只有 10×11：

```python
xs=[x for x in range(x0,x1) if any(sum(px[x,y])>170 for y in range(y0,y1))]
ys=[y for y in range(y0,y1) if any(sum(px[x,y])>170 for x in range(x0,x1))]
print('ink %.1f x %.1f vp' % ((max(xs)-min(xs)+1)/1.6125, (max(ys)-min(ys)+1)/1.6125))
```

4. 和参考图同尺寸并排：参考端按 **NEAREST** 放大 density 倍再拼，别用 LANCZOS
   （重采样会把细描边糊粗，导致误判"我们更粗"）。

## 四、本仓库的实测对照（可直接抄参数）

参考端 = Linux 版 telegram-desktop（1px = 1dp），我们的 vp 与 dp 等价，密度 1.6125。

| 图形 | 官方墨迹 | 右间距 | 画法 |
| --- | --- | --- | --- |
| 输入区笑脸 | 22×22 | 56 | Circle 环 stroke1.5 + 方点眼 3×3（±0.21R）+ 宽浅弧 0.52R×0.13R |
| 输入区麦克风 | 18×24 | 14 | 胶囊 8×13 描边 + U 支架 18×9（border 三边+圆底）+ 竖杆 2×3 |
| 顶栏搜索 | 16×16 | 137.5 | 圆环 0.72R + 外伸斜柄 0.34R 旋转 45° |
| 顶栏通话 | 16×16 | 96.5 | Shape+viewPort 粗描边折线，整块 rotate 45° |
| 顶栏视频 | 18×16 | 56.5 | 圆角机身 0.62R 描边 + 描边三角形（**不是实心**） |
| 顶栏更多 | 4×16 | 22.5 | 三个 Circle，点径 4、中心间距 6 |
| 附件回形针 | 19×22 | — | 内外两段 U（border 三边）各 rotate -40° |

## 五、检查清单

- [ ] 图形用的是 Rect/Circle/border 组合，而不是裸 Path？
- [ ] 用了 Path 是否包在 `Shape().viewPort()` 里，且命令坐标落在 viewPort 内？
- [ ] 自定义组件包了居中容器（非正方固有尺寸必需）？
- [ ] 量的是墨迹 bbox，和参考图数值（尺寸 + 到容器边缘的间距）对得上？
- [ ] 对比图用 NEAREST 缩放，没有拿重采样后的图下结论？
