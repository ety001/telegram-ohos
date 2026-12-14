---
name: hmos-symbol-icons
description: "Use when an ArkTS/ArkUI (.ets) UI needs icons — before drawing any Path/Rect glyph, check the built-in HM Symbol library (SymbolGlyph / $r('sys.symbol.*')). Covers how to look up symbol names in the SDK, the attribute surface (fontSize / fontColor / fontWeight / renderingStrategy / symbolEffect), multicolor and animated symbols, naming conventions, measured optical sizing, and the traps (fontColor must be an array, 'more' is a grid not ⋮, fontSize is not the ink size)."
---

# HM Symbol 图标库（SymbolGlyph）

ArkUI 自带系统符号库（本机 SDK 实测 **7242** 个），图标随系统字体渲染，光学重心与
描边宽度天生统一。**要在 .ets 里画图标时，先翻这个库，别上来就手绘 Path/Rect** ——
手绘的图标放在系统图标旁边，重心和描边粗细的差异一眼就能看出来。

本工程的封装在 `entry/src/main/ets/components/Icons.ets`：

```ts
@Component
export struct SymbolIcon {
  symbol: Resource = $r('sys.symbol.magnifyingglass');
  iconSize: number = 18;
  iconColor: string = '#6C7883';

  build() {
    SymbolGlyph(this.symbol)
      .fontSize(this.iconSize)
      .fontColor([this.iconColor])   // 注意：是数组
  }
}

// 用法
SymbolIcon({ symbol: $r('sys.symbol.phone_fill'), iconSize: 18, iconColor: ChatUi.ICON_FG })
```

## 一、怎么知道有哪些符号

符号名在 SDK 里是一份资源表（不在文档站）：

```
$SDK/default/openharmony/ets/build-tools/ets-loader/sysResource.js
```

里面有一段 `symbol: { name: id, ... }`。直接解析出全量名：

```sh
python3 - <<'EOF'
import re
lines = open('sysResource.js').read().split('\n')
names = [m.group(1) for l in lines
         for m in [re.match(r'\s+([a-z0-9_]+):\s*\d+,', l)] if m]
print(len(names))
print([n for n in names if 'phone' in n][:20])
EOF
```

**不要凭猜写 `$r('sys.symbol.xxx')`**：名字不存在时编译期报的是资源找不到，噪音很大。

命名后缀的语义（便于组合搜索）：

| 后缀 | 含义 |
| --- | --- |
| `_fill` / `_filled` | 实心版本（910 个） |
| `_slash` | 禁止/划线态 |
| `_badge_xxx` | 带角标 |
| `_circle` / `_circle_fill` | 圆形底板 |
| `_badge_ai` / `_badge_satellite` | 系统功能角标 |

## 二、已在本工程验证过的名字

| 用途 | 符号 | fontSize | 实测墨迹 |
| --- | --- | --- | --- |
| 搜索 | `magnifyingglass` | 18 | 15.5×14.9 |
| 通话 | `phone_fill` | 18 | 15.5×14.9 |
| 视频 | `video` | 20 | 18.6×11.8 |
| 附件 | `paperclip` | 22 | ~16×20 |
| 表情 | `face_smiling` | 23 | 21.7×21.1 |
| 麦克风 | `mic` | 26 | 16.1×22.3 |
| 发送 | `paperplane` / `paperplane_fill` | — | — |

其它常用名（均已确认存在）：`xmark`、`xmark_circle`、`plus`、`minus`、`checkmark`、
`chevron_left/right/up/down`、`arrow_left/right`、`trash`、`bell`、`bell_fill`、
`person`、`person_fill`、`lock`、`lock_open`、`star`、`heart`、`info_circle`、
`questionmark_circle`、`house`、`house_fill`、`magnifyingglass_circle`。

## 三、属性面

| 属性 | 说明 |
| --- | --- |
| `fontSize(number\|string\|Resource)` | 图标字号 |
| `fontColor(Array<ResourceColor>)` | 颜色**数组**；SINGLE 模式下只有第一个生效 |
| `fontWeight(100~900 \| FontWeight)` | 调符号笔画粗细，细体/粗体不必换图标 |
| `renderingStrategy(SymbolRenderingStrategy)` | 见下 |
| `effectStrategy(SymbolEffectStrategy)` | `NONE` / `SEQUENTIAL`（与 symbolEffect 互斥） |
| `symbolEffect(effect, isActive\|triggerValue)` | 单发动效，见下 |

渲染策略三档：

- `SINGLE = 0`（默认）：单色，多个颜色只取第一个。
- `MULTIPLE_COLOR = 1`：多色，最多 3 色，按图层顺序生效（层数不足时多余颜色忽略）。
- `MULTIPLE_OPACITY = 2`：分层透明，第一层 100%、第二层 50%、第三层 20%。

```ts
SymbolGlyph($r('sys.symbol.bell'))
  .fontSize(24)
  .renderingStrategy(SymbolRenderingStrategy.MULTIPLE_COLOR)
  .fontColor(['#5288C1', '#EF5959', '#FFFFFF'])
```

动效类（`symbolglyph.d.ts` 内置 7 个）：`ScaleSymbolEffect`、`HierarchicalSymbolEffect`、
`AppearSymbolEffect`、`DisappearSymbolEffect`、`BounceSymbolEffect`、
`ReplaceSymbolEffect`、`PulseSymbolEffect`。

```ts
SymbolGlyph($r('sys.symbol.heart_fill'))
  .symbolEffect(new BounceSymbolEffect(), this.liked)   // 第二参 true/false 或 triggerValue
```

注意：`effectStrategy` 与 `symbolEffect` **只能二选一**，同时设不生效。

## 四、坑

1. **`fontSize` ≠ 墨迹尺寸**：fontSize 18 的搜索图标实测墨迹 15.5（约 0.86 倍），
   与参考图对齐时要量墨迹、按比例反推 fontSize，别直接抄参考的像素值。
   不同符号的内边距还不一样（`mic` 天生窄长，26 号才 16.1 宽）。
2. **`fontColor` 必须传数组**，传字符串编译不过。
3. **`more` 是九宫格**（应用抽屉），不是竖排三点；`ellipsis_*` 系列都是带气泡的省略号。
   竖排三点系统库里没有 → 只能手绘三个 `Circle`（见 `arkui-shape-icons` skill）。
4. **不要和手绘图标混排**：系统符号有内置光学重心，混用后大小/粗细对不上非常明显。
5. 符号是矢量的，`fontWeight` 只调笔画粗细，不会像位图那样糊。

## 五、验证

改完图标照例抓窗口量墨迹，别靠眼睛（见 `ohos-app-screenshot` skill）：

```sh
python3 scripts/shot_app_window.py /tmp/app.png --scale 0.5 --json
```

检查清单：

- [ ] 符号名是从 `sysResource.js` 查出来的，不是猜的？
- [ ] `fontColor` 用的是数组？
- [ ] 墨迹尺寸（不是 fontSize）与设计稿/参考图一致？
- [ ] 同一排图标的墨迹中心对齐（差值 ≤1vp）？
- [ ] 系统库里确实没有对应符号，才退回手绘？
