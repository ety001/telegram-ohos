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
- 生效方式：切主题后 `router.clear()` + `replaceUrl(pages/Index)` 重建页面树
  （原因见 §4 —— ArkUI V1 属性表达式不参与脏检查）。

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
  切主题后 build 重跑（Text 内容都变了）但背景色/文字色不回写。必须重建页面树。
- 全局单例字段跨 ability/页面 **不可靠**（观察到两个实例），真源改 AppStorage。

## 5 遗留

- 切主题会 `router.clear()` 回会话列表（丢当前页面栈）——官方是原地瞬时切换，需改双分支
  强制重建或迁移 State V2。
- 登录流程页（AuthUi 一套页面）仍固定深色，未接主题。
- 日间聊天区背景为平铺 `#E6EBEE`，官方日间是墙纸图（渐变/图案），未做。
- 浅色档未做影子（官方日间气泡/卡片有 `msgInShadow`），当前无阴影。
- 部分硬编码色（如媒体占位气泡文字色、部分图标色）未全部走 token，浅色下可辨识但非官方值。

## 5 登录页主题化（2026-12-21）

- `pages/AuthUi.ets` 颜色 token 由 `static readonly` 改为 `static get` → `ThemeStore.pick(...)`：
  CARD_BG→SEARCH_BG、INPUT_BG→INPUT_BG、ACCENT→ACCENT、TEXT_PRIMARY/SECONDARY→同名键、
  TEXT_ERROR→BUBBLE_ERROR、TEXT_OK→ONLINE_DOT、ACCENT_DISABLED→新增浅色值 `#A9D4F0`。
- 机制与 ChatUi 相同（普通 getter + 页面重建生效）；登录页仅在未登录时出现，登出即重建。
- ⚠️ 未做登出态视觉验收（避免真实账号登出需重新收码）；代码路径与 ChatUi 完全同构，
  构建通过。后续如有登出场景顺手截图复核。
