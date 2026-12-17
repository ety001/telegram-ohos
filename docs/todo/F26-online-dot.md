# F26 在线点尺寸对齐

> BACKLOG 条目：`F26 | 在线点尺寸对齐 | 官方 10px / 描边 2px / skip(0,2)；现 10vp 实心 + 14vp 圈（约大 60%）`

## 0 官方定义（tdesktop 源码实证）

`Telegram/SourceFiles/dialogs/dialogs.style`：

```
dialogsOnlineBadgeStroke: 2px;
dialogsOnlineBadgeSize:   10px;
dialogsOnlineBadgeSkip:   point(0px, 2px);
dialogsOnlineBadgeDuration: 150;   // 出现/消失动画
```

绘制（`dialogs_row.cpp` `paintCornerBadge`，约 500~525 行）：

```
pen = QPen(Qt::transparent); pen.setWidthF(stroke);        // 2px 透明描边
q.setBrush(active ? dialogsOnlineBadgeFgActive : dialogsOnlineBadgeFg);
q.drawEllipse(QRectF(
    photoSize - skip.x - size,      // 46 - 0 - 10 = 36
    photoSize - skip.y - size,      // 46 - 2 - 10 = 34
    size, size));                   // 10×10
```

关键点：
- 实心圆 **10px**，透明描边 2px（= 与头像之间 2px 的间隙，`CompositionMode_Source` 挖空，
  不是画一个深色圈）；
- 位置：**右缘与头像右缘齐平**（skip.x = 0），**下缘内缩 2px**（skip.y = 2）；
- 即含间隙的外框 14×14，其右缘比头像右缘多出 2px（间隙那一半），下缘与头像下缘齐平。

## 1 范围

- 只改 `components/ChatAvatar.ets` 的在线点几何（列表行与其它用 ChatAvatar 的地方共用）。
- 不改颜色（`#85DE85` = historyPeer2NameFg 绿，已对齐）。
- **不做**：出现/消失 150ms 动画（ArkUI 需 animateTo 包裹状态，另立）。

## 2 任务

- [x] 0. 去掉 `markAnchor({x:'50%',y:'50%'})`（它把 14vp 外框居中在头像角点上 → 绿点一半悬在头像外，
      视觉上偏大且位置不对）。
- [x] 1. 外框 14×14 用 `Stack(alignContent: BottomEnd)` 默认对齐 + `.offset({ x: 2, y: 0 })`，
      使 10vp 实心圆的右缘贴头像右缘、下缘内缩 2vp。

## 3 验收

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 绿点直径 ≈10vp | ✅ 像素量测：16×15px @density 1.6125 ≈ 9.9vp |
| 2 | 绿点右缘与头像右缘齐平、下缘内缩 ≈2vp，不再半悬头像外 | ✅ 截图 t2c.png（强制 online 渲染）+ 像素分析：头像像素到 x≈71，2px 间隙后绿点 74..89 |
| 3 | 无绿点时不产生任何布局变化 | ✅ 截图像素比对（行高/头像位置不变） |

## 4 已知偏差

- 透明描边用「列表底色圆」模拟（官方是挖空透明）。列表行底色恒为 `ChatUi.LIST_BG`，视觉等价；
  若将来头像放进其它底色的容器（如资料页大图），这条假设要复核。
- 未做 150ms 出现/消失动画。

## 5 验证记录（2026-12-17）

- 验证方式：截图链路无法保证有真实在线联系人，临时在 `Index.chatRow` 把 `online` 写成 `true`
  渲染后量测，**验证完已还原**为 `item.online`（`grep TEMP-F26` 为空）。
- 量测：绿点 bbox 16×15px（≈9.9vp，官方 10px）；其右侧 2px 为列表底色间隙；
  头像可见像素右缘 ≈x71、绿点本体 x74..89 → 绿点右缘落在头像圆形边界外侧的间隙带内，
  与官方 `skip(0,2)` 语义一致（右贴边、下内缩）。
- 对比旧实现：`markAnchor(50%,50%)` 让 14vp 外框以角点为中心 → 约 7vp 露在头像外，
  且整个 14vp 外框都是可见的底色圈，所以肉眼看「偏大约 60%」。
