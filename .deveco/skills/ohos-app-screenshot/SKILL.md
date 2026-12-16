---
name: ohos-app-screenshot
description: "Use when capturing or measuring the running app's UI on a HarmonyOS device (2in1/phone/tablet) — verifying layout after a change, comparing against a reference screenshot, or reading pixel sizes/spacing/font metrics off the screen. Covers the app-window-only screenshot workflow, auto-cropping out the desktop, reading exact node rects, and the common traps (lock screen looks like a blank wallpaper, devecocli ui screenshot is display-level, JPEG destroys color values)."
---

# 抓取并量测鸿蒙应用窗口

HarmonyOS 的截图能力只有「整屏」一级，没有窗口级截图。整屏图里混着桌面、DevEco Studio 等
无关内容，既不能直接看效果，也没法按像素量尺寸。本工程的做法是：**整屏抓 → 按应用调色板
自动裁出窗口 → 得到纯应用内容的无损 PNG**，脚本已入库：`scripts/shot_app_window.py`。

## 标准流程

```sh
# 0) 应用窗口必须在前台（被 DevEco Studio 盖住时会判定「未找到窗口」）
hdc shell "aa start -b com.ety001.telegramohos -a EntryAbility"
devecocli ui window list            # 确认 telegramohos0 的状态列为 true

# 1) 抓窗口 + 顺带输出 vp 尺寸（--thumb 方便人眼快速看）
python3 scripts/shot_app_window.py /tmp/app.png --scale 0.5 --json
# -> {"display_px":[3120,2080],"box_px":[515,390,2605,1724],
#     "window_px":[2090,1334],"density":1.6125,"window_vp":[1296.1,827.3]}

# 2) 量硬指标时不要靠眼睛，直接读节点矩形
devecocli ui layout --window <id> --format json
```

`box_px` 已对齐应用内容区（不含系统标题栏），可直接当作量测原点：
x 方向以窗口左缘为 0，y 方向以标题栏下沿为 0。

## 备选抓屏命令（都是整屏）

| 命令 | 说明 |
| --- | --- |
| `hdc shell "uitest screenCap -p /data/local/tmp/x.png"` | 无损 PNG，最快（~50ms）；脚本默认用它 |
| `hdc shell "snapshot_display -f /data/local/tmp/x.png -t png"` | 同为整屏无损；脚本的兜底 |
| `devecocli ui screenshot --path <dir>` | 全屏 PNG，最省事，但同样不裁窗口 |

三条都需要 `hdc file recv` 把图拿回本地（`devecocli ui screenshot` 除外）。

## 坑（都真踩过）

1. **锁屏会伪装成「工具坏了」**：设备锁屏时抓到的只是壁纸，看起来像截图功能失效。
   此时 `devecocli run` 会报 `Error Code:10106102 ... device screen is locked`。
   先解锁再抓；模拟器/真机都不会自动解锁。
2. **窗口被遮挡 = 扫描不到**：`find_window_box` 按应用 Night 主题调色板定位窗口，
   窗口被其他窗口盖住时会直接报「未找到应用窗口」。用 `aa start` 抬到前台即可。
3. **别用 JPEG 中转**：JPEG 会重采样颜色，`#0E1621` 这类底色会被改成邻近值，
   量配色直接报废。只用 PNG。
4. **`devecocli ui layout` 的 rect 是 `[x1,y1,x2,y2]`**（左右/上下边界），
   不是 `x,y,width,height`，直接当宽高用会差一个原点。
5. **`--display` 只有一个默认屏**，`:0` 之外的 displayId 在 2in1 上没有意义。
6. 裁剪框允许 ±1px 抖动（网格定位 + 众数精修），量 1~2vp 级别的差异时用 `ui layout` 复核。

## 换算

`vp = px / density`。密度取 `hdc shell "hidumper -s DisplayManagerService -a -a"`
里的 `Density`（本仓库目标机为 1.6125；不要用 `-a screen`，那份输出里没有 Density）。

## 与参考图对比

参考端（官方桌面端）截图按同尺寸对齐后并排看：先把两侧缩放到同一 vp 宽度，
再按相同比例叠加比对；颜色用取色器确认（`#17212B` 列表底 / `#0E1621` 聊天底 /
`#2B5278` 自己气泡）。本工程的几何标准值来自 tdesktop 的 `*.style` 源码实值，
不靠参考图反推，参考图只用于验证。

## 相关 skill

- 端到端验收（注入点击、调试钩子、窗口焦点、读失败错误文本、失败态断言）见
  `ohos-realdata-verify`；本 skill 只管"抓到窗口图并量测"这一段。
