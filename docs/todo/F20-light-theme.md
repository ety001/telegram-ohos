# F20 深色 / 浅色主题切换

> BACKLOG 条目：`F20 | 浅色主题切换 | 无`

## 1 配色来源

- 深色档：沿用既有 ChatUi 常量（tdesktop Night palette 实测值）。
- 浅色档：`Telegram/Resources/day-blue.tdesktop-theme`（zip，内含 `colors.tdesktop-theme`）实测键值：
  `windowBg #ffffff` / `windowBgOver #f1f1f1` / `windowSubTextFg #999999` /
  `windowBgActive #40a7e3`（取现代默认 `#3390ec`）/ `msgOutBg #def1fd`（我们取官方日间常用 `#EFFDDE`）/
  `msgInBg = windowBg` / `msgInDateFg #a0acb6` / `msgOutDateFg #86a8c2` /
  `dialogsBgActive #419fd9` / `dialogsOnlineBadgeFg #4dc920` / `dialogsUnreadBgMuted #bbbbbb` /
  `historyOutIconFg #059de8` / `activeLineFg #37a1de`。

## 2 实现

- `core/ThemeStore.ets`：浅色表（34 个 token）+ `pick(key, dark)`；
  真源放 **AppStorage `uiThemeMode`**（实测全局单例字段在 ability 侧与页面侧不一致）；
  落盘 `filesDir/theme.json`（与 DraftStore 同法）。
- `pages/ChatUi.ets`：34 个颜色常量改为 `static get` → `ThemeStore.pick(name, 深色值)`；
  几何常量与头像/名色数组不变。
- `pages/SettingsPage.ets`：新增「外观 · 浅色主题」开关（列表第一项）。
- `EntryAbility.onCreate`：`ThemeStore.init(filesDir)`。
- 生效方式：**原地瞬时**——`ThemeStore.setMode` 真实切换时自增 AppStorage `uiThemeRev`；
  各路由页 build 根为 `themeRev` 奇偶双分支（`if (this.themeRev % 2 === 0) { this.pageRoot() } else { this.pageRoot() }`），
  翻转即整页重挂载、token 重取色，页面栈不动（2026-12-22 起，替代 router.clear()+replaceUrl，见 §6）。

## 3 验收（真机）

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 设置页出现「浅色主题」开关 | ✅ ra1f.png（开关默认关） |
| 2 | 开启后落到浅色会话列表 | ✅ rn1f.png：白底列表、深色标题、选中行 #419FD9 |
| 3 | 聊天页浅色 | ✅ ro1f.png：聊天区浅灰底、自己气泡浅绿、对方气泡白、日期灰 |
| 4 | 重启后保持浅色 | ✅ rp1c.png（冷启动即白底，`theme.json` = light） |
| 5 | 关回深色无回归 | ✅ rq1f.png（列表/聊天页恢复 Night 配色，`theme.json` = dark） |

## 4 关键坑（已归档 skill §十一）

- **ArkUI V1 属性表达式只求值一次**：`ChatUi.X` 是普通 static getter，不在脏检查里，
  切主题后 build 重跑（Text 内容都变了）但背景色/文字色不回写。必须重挂载页面树
  （§6 的奇偶双分支方案，不再需要 router.clear）。
- 全局单例字段跨 ability/页面 **不可靠**（观察到两个实例），真源改 AppStorage。

## 5 遗留

- 登录流程页主题化的登出态视觉验收（代码路径已同构，见 §7 登录页主题化）。
- ~~日间聊天区背景平铺 `#E6EBEE`~~ → 已做渐变近似（§8.2）
- ~~浅色档无影子~~ → 已按 msgInShadow 实值落地（§8.1）
- ~~部分硬编码色未走 token~~ → 已清扫，含浅色不可见真 bug 修复（§8.3）

## 6 原地瞬时生效（2026-12-22）

需求：任意页面深度切主题 → 全部界面原地瞬时变色、页面栈保留、无需重启（官方行为）。

**方案**：`setMode` 自增 AppStorage `uiThemeRev`（同值幂等不自增）；12 个路由页统一改造——
原 build 正文整体挪入 `@Builder pageRoot()`，build 根改为静态 `Column(100%×100%)` +
`themeRev` 奇偶 if/else 双分支调 `this.pageRoot()`。翻转时 ifElseBranchUpdateFunction
销毁旧分支整棵子树、重建新分支 → 所有 ChatUi/AuthUi token 重新求值。页面 struct 的
@State 成员存活（重建的只是节点树）——实测 Index 的选中会话在重挂载后保留、右栏会话不丢。

**方案的两次失败尝试（重要）**：
1. `ThemeRebuild` 独立组件 + 尾随闭包传内容 → 编译期 `arkts-no-standalone-this`
   （尾随闭包按 standalone function 校验，禁 `this`）。
2. 改 `ThemeRebuild({ content: this.pageRoot })` 方法引用传 @BuilderParam → **编译过但运行必崩**
   （jscrash `Cannot read property bind of undefined`：@BuilderParam 在子组件上下文调用时
   `this` 为 undefined，pageRoot 内 `this.chatListColumn()` 直接炸）。结论：**内容含 `this` 的
   页面级重建只能用 if/else 写在页面自己的 build 里**，不能抽公共组件。

**验收（真机）**：

| # | 验收项 | 结果 |
|---|---|---|
| 1 | 会话内切主题：栈保留 + 原地瞬时 | ✅ 设置页切浅色原地变色（scr_thumb 存证 f20_light_settings），返回后列表浅色 + ETY001 右栏保留 |
| 2 | 列表页切主题 | ✅ 返回后的列表/会话面板浅色完整（白底列表、选中行 #419FD9、浅绿/白气泡） |
| 3 | 深色回归 | ✅ 再切回深色原地生效：设置页/列表/会话全部恢复 Night（f20_dark_list.png） |
| 4 | 重启保持 | ✅ 浅色下冷启动直接白底（theme.json=light），TDLib 连接正常 |

遗留同步：§5 原「router.clear 丢栈」条目已删除（本节解决）；State V2 迁移不再需要。

## 7 登录页主题化（2026-12-21）

- `pages/AuthUi.ets` 颜色 token 由 `static readonly` 改为 `static get` → `ThemeStore.pick(...)`：
  CARD_BG→SEARCH_BG、INPUT_BG→INPUT_BG、ACCENT→ACCENT、TEXT_PRIMARY/SECONDARY→同名键、
  TEXT_ERROR→BUBBLE_ERROR、TEXT_OK→ONLINE_DOT、ACCENT_DISABLED→新增浅色值 `#A9D4F0`。
- 机制与 ChatUi 相同（普通 getter + 页面重建生效）；登录页仅在未登录时出现，登出即重建。
- ⚠️ 未做登出态视觉验收（避免真实账号登出需重新收码）；代码路径与 ChatUi 完全同构，
  构建通过。后续如有登出场景顺手截图复核。

## 8 遗留清扫三件套（2026-12-22，均按 tdesktop-fidelity 取实值）

### 8.1 浅色档气泡投影（de6f03e）

- 官方实值（day-base colors.tdesktop-theme）：`msgInShadow #748ea229` / `msgOutShadow #3ac3461d`，
  形态为 `msgShadow=2px` **无模糊硬投影**（cached_round_corners.cpp `FillRoundShadow`：气泡正下方
  2px 实色带 + 底角圆角图）；Night 下两键 alpha=00（无投影）。
- 落地：token `BUBBLE_SHADOW_IN/OUT`（dark 回退全透明），8 类气泡容器统一挂
  `.shadow({radius:2, offsetY:2})`（reaction 小胶囊与气泡尾巴除外）。
- **坑：`shadow radius:0` 在本机不渲染**（任何像素都不出，radius 必须 >0）——改 2 后生效。
  与官方"零模糊"的偏差：实测投影带 ~5px 软渐变（#D7DFE4→底色），起点色与官方 alpha 混合
  预测 #D4DCE2 基本一致。已像素验证 in/out 两侧；深色下气泡底→背景干净过渡无投影（零回归）。

### 8.2 日间墙纸（930b114）

- 官方 `day-base/background.jpg` 为 512×512 柔和多色渐变（取样 TL 橄榄黄/中薄荷绿/BR 奶油白）。
  **版权铁律：第三方原图不入库**。
- 落地：自设色标渐变近似（非官方复刻布局）——`ChatUi.WALLPAPER_LIGHT` 四停点
  （#CBD594→#9FBE97→#D9DCC2→#E3E4CE，RightBottom 主轴）+ `ChatPanel` 根容器/`ChatPage` 挂
  `linearGradient`；深色回退双停点同色 #0E1621（= 原平铺观感，零回归）。
- 可读性：incoming 白气泡清晰；out 浅绿气泡靠投影+自身色差区分——第一版中段绿色过深
  （#8FB489）导致 out 对比不足，提亮中段并提前转奶油白后达标。
- **ArkTS 坑：`linearGradient.colors` 元组是 `[color, stop]` 顺序**（写反编译报 Type not assignable）。
- 偏差记录：官方为多色斑状 mesh 渐变，我们为单轴四停点线性——整体色调一致但无斑状纹理。

### 8.3 硬编码色清扫（08ba511）

- **真 bug 实证**：out 气泡正文/链接切片基色硬编码 `#E4ECF2`（Night 字色），浅色下叠加在
  #EFFDDE 气泡上**不可见**（像素采样证实：darkest text px = #E4ECF2）。
- 修复：新 token `BUBBLE_TEXT_OUT`（dark #E4ECF2 / light #000000，官方 historyTextOutFg=windowFg）
  ——正文、segmentColorOf、文件名、文件图标墨迹（4 Rect）、下载钮共 10 处替换。
- 语音波形校准为官方实值 `msgWaveformIn/OutActive·Inactive`：day in=#3390EC/#D4DEE6、
  out=#5EBD66/#ADE3AE；night in=#549CD7/#4C5661、out=#FFFFFF/#FFFFFF2D（原 #62B2FD/#4B7FB3
  为非官方近似，一并校准——深色 out 波形外观有变化，属向官方对齐）。
- **判定保留（主题无关，不强行 token 化）**：媒体遮罩上的白字/时长胶囊（黑色 scrim 两主题
  通用）、选中染色、投票对错绿、位置卡深色底、F35 主题无关按钮叠加色、错误红点白字。
- 扫描方法：grep 全部 `#hex` → 按"注释 vs 代码"、"是否 isOutgoing 条件"、"是否黑 scrim 上的
  白字"三问分类。

## 9 剩余

- 登录流程页主题化的登出态视觉验收。
- 墙纸斑状纹理近似（当前单轴渐变）；浅色阴影与官方零模糊形态的逐 px 对齐（当前 radius:2 近似）。

## 10 全局回归冒烟（2026-12-23，任务包 D）

切浅色→重启→切深色三连（含 F25 尾巴/F20 墙纸/F14 定时面板等新 UI 同框）：

- f20_a_light_chat.png：浅色列表原地切换 ✓
- f20_b_light_chat2.png：浅色会话（墙纸渐变+out 气泡投影+尾巴，可读性 ✓）
- f20_c_light_restart.png：冷启动浅色保持 ✓
- f20_d_dark_back.png：切回深色零回归 ✓（无浅色残留、投影消失）
- theme.json 翻转正确（light→dark）
