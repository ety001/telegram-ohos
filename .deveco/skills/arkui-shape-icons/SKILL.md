---
name: arkui-shape-icons
description: "Use when drawing custom icons/vector shapes in ArkTS-ArkUI (.ets) — Path, Shape, Circle, Rect, border, or any hand-drawn glyph — and especially when a shape renders wrong: too small, clipped, offset, or squeezed inside a Stack/Row. Covers which primitives render predictably, what Path actually does with width/height, the custom-component centering trap, and the measure-mask-compare loop used to verify pixel geometry against a reference."
---

# ArkUI 手绘图标：哪些画法稳、画歪了怎么查

## 零、先别画：系统 HM Symbol 库优先

API 12+ 自带 7000+ 个系统符号（`SymbolGlyph($r('sys.symbol.xxx'))`），光学重心与描边
天然统一。**手绘之前先查系统库**，用法、符号名清单与坑见 `hmos-symbol-icons` skill。

只有系统库里确实没有的才手绘（本工程案例：竖排三点 ⋮）。

## 一、`Path` 到底怎么画（三次实测的结论）

**`Path` 按命令坐标直接绘制，不会按 `width/height` 缩放命令，并按自身声明框裁剪。**
声明框和命令的墨迹范围不一致时，就会出现"声明 15.3 宽、只画出 11 宽""9×18 的轮廓
只剩 5×11 残片"这类诡异现象——本工程的麦克风支架、气泡尾巴、通话图标都栽在这里。

推论（照做即可）：

- 命令的**墨迹范围**必须铺满声明框（含 `strokeWidth/2`，否则描边被裁掉一半）；
- 需要位移就用 `translate`，但位移后仍要落在声明框内；
- 弧线用 `Q`（二次贝塞尔）最稳，`A`（椭圆弧）要确认 `sweep-flag`：从左到右画下凸弧是 `1`。

> 描边/填充图形优先用 `Rect` / `Circle` / `border` 拼合（布局级绘制，尺寸由盒子决定，
> 完全不受上面这些影响）；确实需要曲线/斜线时才退回 `Path`。

## 二、稳定画法清单

| 需求 | 稳的做法 | 不要用 |
| --- | --- | --- |
| 圆环、实心点 | `Circle().fillOpacity(0).stroke()` / `.fill()` | — |
| 圆角矩形、胶囊 | `Rect().radius()` | — |
| 方点眼、竖杆 | 小 `Rect().radius(小值)` | 用 `Path` 画方块 |
| U 形 / 括号 / 托架 | `Row().border({width:{left,right,bottom}, radius:{bottomLeft,bottomRight}})` | `Path` 画弧 |
| 任意路径 | `Path()`，且命令墨迹铺满声明框 | 声明框与命令范围不一致 |
| 倾斜摆放 | 对整块 `.rotate({angle})`，坐标仍按正放写 | 在命令里手算旋转 |

`Shape + viewPort` 并不保险：实测它在 `Stack` 里同样会按自身几何缩放，通话图标因此
只渲染出 0.73 倍。真要可控就回到"命令铺满声明框"的裸 `Path`，或者干脆用 `border` 拼。

## 三、自定义组件居中的坑

非正方内部的图标（如 18×24 的麦克风）**不能**直接 `MicIcon().width(44).height(44)`——
自定义组件内部 `Stack` 的固有尺寸非正方时，外层设 44×44 会把它按起始角摆放，
图标整体偏移（本工程实测左移 13vp）。正确写法是包一层居中容器：

```ts
Column() { MicIcon({ iconSize: 20 }) }
  .width(44).height(44)
  .justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Center)
```

## 四、画歪了怎么查（别靠眼睛）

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

## 五、本仓库的实测对照

参考端 = Linux 版 telegram-desktop（1px = 1dp），我们的 vp 与 dp 等价，密度 1.6125。

| 图形 | 官方墨迹 | 右间距 | 画法 |
| --- | --- | --- | --- |
| 输入区笑脸 | 22×22 | 56 | Circle 环 stroke1.5 + 方点眼 3×3（±0.21R）+ 宽浅弧 0.52R×0.13R |
| 输入区麦克风 | 18×24 | 14 | 胶囊 8×13 描边 + U 支架 18×9（border 三边+圆底）+ 竖杆 2×3 |
| 顶栏搜索 | 15.5×14.9 | 141.4 | `sys.symbol.magnifyingglass` fontSize 18 |
| 顶栏通话 | 15.5×14.9 | 103.6 | `sys.symbol.phone_fill` fontSize 18 |
| 顶栏视频 | 18.6×11.8 | 64.8 | `sys.symbol.video` fontSize 20 |
| 顶栏更多 | 4.3×16.1 | 26.7 | 三个 Circle，点径 4、中心间距 6（系统库无竖排三点） |
| 附件回形针 | 19×22 | — | 内外两段 U（border 三边）各 rotate -40° |

## 六、`overlay` 里画外挂图形：`Path` 会缩放，负 `offset` 会失效

两条都是实测（气泡尾巴 F25）：

1. **`Path` 在 overlay 里被按内容缩放**：声明 9×18、命令也是 9×18，实测只渲染出约 5×11 的残片。
   同尺寸用 `Image($rawfile('x.svg'))` 就精确（声明 6vp → 实测 9~10px @1.6125）。
   → 外挂装饰图形优先 SVG 素材 + `fillColor`，别用 `Path`。
2. **`overlay(..., { offset: { x: 负值 } })` 不生效**（向外左侧完全画不出来），
   正 offset 正常 → 改用 `align: BottomStart/BottomEnd` 定位，再让子元素自身 `.translate({ x: ±N })` 外移。

**定位手法（比盲猜快 10 倍）**：把目标图形临时 `fillColor('#FF0000')`，截图后全屏按
`r>150 && g<90 && b<90` 扫红像素并做 y 聚类——一次就能判断"画没画、画在哪、多大"。
量最终形状时再换回真色、按背景色阈值转 ASCII 掩码。

**参考图标是灰度蒙版时**：tdesktop 的 `bubble_tail@2x.png` alpha 全 255，轮廓藏在明度里。
取点方法：`Image.open(f).convert('L')` 后逐行找第一个 >40 的 x，按 `px/(2*scale)` 换算成 vp，
直接得到轮廓折点；镜像方向不要照抄同一份路径（一侧必须水平翻转）。

## 七、Canvas + lottie：加载必须放 `onReady`

自绘动画（tgs 贴纸）走 `@ohos/lottie` + `Canvas(this.ctx)`。**坑**：在 `aboutToAppear`
里 `loadAnimation` 会立刻被销毁，日志是
`animation start taskpool!` → `animation destroy, canvas uniqueId: undefined` → `destroyed with 0 fps`，
屏幕一片空白（进程日志看起来"跑过了"，极易误判为动画库不兼容）。

正确姿势：只在 `Canvas.onReady(() => { this.load(); })` 里加载；`aboutToDisappear` 里
`animation.destroy()`（列表滚动的贴纸会反复创建，不销毁必泄漏）。

**按视口启停**：外层包一层 `Column().onVisibleAreaChange([0.0, 0.5], cb)`，把 `ratio > 0.2`
落到 `@Prop @Watch('onPlayingChanged') playing`，回调里 `item.play()/pause()`；
`loadAnimation` 的 `autoplay` 用挂载时的 `playing` 值（滚出视口新建的实例不该白跑）。
验证手法：暂停后间隔 2s 截两帧，**md5 必须完全相同**；续播后两帧必须不同。

## 八、检查清单

- [ ] 系统符号库里确实没有对应图标（而不是没查）？
- [ ] 图形用的是 Rect/Circle/border 组合，而不是裸 Path？
- [ ] 用了 Path 是否包在 `Shape().viewPort()` 里，且命令坐标落在 viewPort 内？
- [ ] 自定义组件包了居中容器（非正方固有尺寸必需）？
- [ ] 量的是墨迹 bbox，和参考图数值（尺寸 + 到容器边缘的间距）对得上？
- [ ] 对比图用 NEAREST 缩放，没有拿重采样后的图下结论？
