# F27 存量 Path 图标重画

> BACKLOG 条目：`F27 | 存量 Path 图标重画 | Path commands 渲染约为声明 2/3；需改 Polygon(vp)（SendIcon 等）`

## 0 问题

ArkUI `Path().commands('M…L…')` 里的坐标单位与 `width/height`（vp）语义不一致，
实测墨迹只有声明尺寸的约 **2/3**，导致同一行里手绘图标明显偏小、与系统 Symbol 图标不齐。

## 1 改法

统一换成**受 vp 约束的形状组件**，坐标按 `iconSize` 现算：

| 图标 | 原实现 | 现实现 |
|---|---|---|
| `SendIcon`（纸飞机，实心） | `Path.commands` 20×20 固定坐标 | `Polygon.points`，比例取自官方 20×20 轮廓（0.075/0.125 → 0.925/0.475 → 0.075/0.825 → 0.23/0.475） |
| `BackIcon`（‹） | `Path.commands` 三段折线 | `Polyline.points` 三段 + `strokeLineJoin(Round)` |
| `DownIcon`（↓） | 一条 `Path` 内含竖线+箭头 | 两条 `Polyline`（竖线 / 箭头折线） |

## 2 验收

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 三个图标墨迹尺寸与声明的 `iconSize` 一致（18/20/18vp） | ✅ 截图 nc1k.png（临时自检条并排渲染，验证后删除）；相较改动前明显变大、比例正常 |
| 2 | 发送按钮图标正常 | ✅ 截图 na1i.png（输入栏右侧蓝色纸飞机） |
| 3 | 无编译/运行回归 | ✅ build 通过，切会话/输入/发送正常 |

## 3 遗留

- `DownIcon` 的箭头折线用两条 Polyline 叠放，接缝处圆角靠 `strokeLineCap(Round)` 掩盖；
  如需严格单笔画可换 `Polyline` 多点（竖线+箭头连成一条，官方也是单笔画）。
- `MessageBubble.ets` 里仍有 `Path` 用法（气泡尾巴，`TAIL_RENDERED=false` 未启用）——
  随 F25 气泡尾巴一并处理。
