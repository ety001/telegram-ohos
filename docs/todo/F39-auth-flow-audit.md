# F39 登录流程与路由全面审计

> 起因：F17 扫码登录落地后，用户要求对登录相关全部逻辑与页面跳转做系统性梳理
> （"感觉不是很对"的直觉验证）。本文 = 现状审计 + 问题清单 + 修复记录。

## 1 TDLib 1.8.63 AuthorizationState 全集（td_api.tl :155-207，13 态）→ 全链路映射

| TDLib 态 | AuthService 归一化 | Index.handleAuthRoute | 落点页面 | UI 反馈 |
|---|---|---|---|---|
| waitTdlibParameters | 同名透传 | **无 case（default）** | 不路由（凭证自动应用场景）| chatStatusLine「待配置参数」|
| credentialsMissing/Error（应用层）| 应用层合成 | CredentialsPage ×2 | CredentialsPage | 表单+错误透传 |
| tdInitializing（应用层）| 应用层合成 | **无 case** | 不路由 | chatStatusLine「登录中」|
| waitPhoneNumber | 同名 | PAGE_LOGIN | LoginPage | 手机号表单 |
| waitPremiumPurchase | 同名 | **无 case** | 不路由 | chatStatusLine 无文案（**未支持态**）|
| waitEmailAddress | 同名 | **无 case** | 不路由 | chatStatusLine「待输入邮箱」|
| waitEmailCode | 同名 | **无 case** | 不路由 | chatStatusLine「待输入邮箱验证码」|
| waitCode | 同名 | PAGE_VERIFY | VerifyCodePage | 验证码表单 |
| waitOtherDeviceConfirmation | 同名 | PAGE_QR_LOGIN | QrLoginPage | QR 白卡（F17）|
| waitRegistration | 同名 | **无 case** | 不路由 | chatStatusLine「待注册」|
| waitPassword | 同名 | PAGE_PASSWORD | PasswordPage | 密码表单 |
| ready | 'ready' | 清登录栈 replaceUrl Index | 主界面 | — |
| loggingOut / closed | 同名 | PAGE_LOGIN（F38 修复）| LoginPage | 登出中/已登出 |

结论：核心登录链路（phone/code/QR/password/ready/logout）全覆盖；**邮箱三态与
Premium/Registration 四态无路由**（功能未实现——chatStatusLine 有文案但无操作页面，
用户会卡在上一页）。是否补页面属产品决策，本轮不实现（BACKLOG 注记）。

## 2 页面与返回栈语义

| 页面 | 入口（路由触发） | 出口（页面内动作） | 系统 back 落点 |
|---|---|---|---|
| LoginPage | WAIT_PHONE_NUMBER / LOGGING_OUT / CLOSED / 登录流程各态降级 | 二维码登录→QR 页；代理设置→ProxyPage；获取验证码→VERIFY | Index（栈底）|
| QrLoginPage | WAIT_OTHER_DEVICE（含启动 pending QR 恢复）/ LoginPage 二维码登录 | 使用手机号登录；代理设置→ProxyPage | 栈顶前页（见 P2）|
| VerifyCodePage | WAIT_CODE | 验证成功→状态机推进（无显式出口）| LoginPage |
| PasswordPage | WAIT_PASSWORD | 密码验证成功→状态机推进 | LoginPage |
| CredentialsPage | CREDENTIALS_MISSING/ERROR | 提交成功→状态机推进 | Index（冷启动栈底）|
| ProxyPage | 登录页/QR 页「代理设置」；设置页（登录后）| 返回 router.back() | 各自入口页 |

ProxyPage 双入口栈差异：
- 登录流程：Index→LoginPage→QrLoginPage→ProxyPage（back 逐级回 ✓）
- 登录后：Index→SettingsPage→ProxyPage（back 回设置 ✓）
两栈互不干扰 ✓。

同态防重（lastRoutedState）与 link 轮换：TDLib 每 ~30s 重发 waitOtherDeviceConfirmation
（link 轮换）→ handleAuthRoute 同态防重跳过 ✓（不重复路由）；QrLoginPage 自订
onAuthState 观察者独立吃新 link 重绘 ✓——两者配合正确（F17 已真机验证轮换重绘）。

## 3 边界与恢复路径

| 场景 | 行为 | 判定 |
|---|---|---|
| 启动时 pending QR 恢复 | TDLib 重启重发 waitOtherDeviceConfirmation → Index 路由直达 QR 页（跳过 LoginPage）| 路由正确（官方语义：QR 等待确认中重启应回 QR 页）|
| 同上场景的返回 | 栈=Index→QrLogin，back 落 Index 主界面 | **缺陷 P2**（未登录空态主界面）|
| QR 页「使用手机号登录」| router.back()——有 LoginPage 场景回 LoginPage ✓；冷启动场景 back 落 Index | **缺陷 P2**（同根因）|
| Closed→重建→waitPhoneNumber | CLOSED 已路由 LoginPage；waitPhoneNumber 再次路由 → **LoginPage 双 push** | **缺陷 P1** |
| 主题重挂载（themeRev）与路由 | 路由不受 themeRev 影响；QrLoginPage observer off/on 窗口期错过 link → 下轮轮换自愈 | ✓ |
| loggingOut 中 UI | Index authObserver reset 链触发（列表清空）+ 无路由页面变化（停在设置页）+ chatStatusLine「登出中…」 | 反馈偏弱但状态短暂（~4s），可接受 |
| logOut 需联网 | 断网时 TDLib 挂起（无 LoggingOut 推送）→ 停设置页无反馈 | **缺陷 P3**（fire-and-forget 无结果反馈；与 F17 QR 页连接态映射同理，修复见 F17 §6）|

## 4 问题清单

| # | 级别 | 现象 | 根因 | 修复 |
|---|---|---|---|---|
| P1 | 中 | 登出后返回栈存在两个 LoginPage（CLOSED 与 waitPhoneNumber 各 push 一次）；back 需两次才到设置页 | routeToPage 无"栈顶已在该页"防重 | routeToPage 加 router.getState().path 防重（本轮修）|
| P2 | 中 | 冷启动 pending QR 恢复后，QR 页「使用手机号登录」back 落 Index 未登录空态（栈中无 LoginPage）| 冷启动路由直达 QR 页，栈中无 LoginPage 可回 | 改 pushUrl(PAGE_LOGIN)（配合 P1 防重；本轮修）|
| P3 | 低 | 断网时点登出无任何反馈（fire-and-forget；TDLib 挂起等网络）| logOut 无结果通道 | 已由 connectionState 映射覆盖 QR 页；登出按钮暂不加超时（低频+状态短暂），记录 |
| P4 | 记录 | 邮箱/Premium/Registration 四态无操作页面 | 功能未实现 | BACKLOG 注记；触发时 chatStatusLine 有状态文案，用户卡上一页——真实影响待有此类账号再评估 |
| P5 | 记录 | QR 页↔LoginPage 可无限往返 | 用户主动行为非死胡同 | 不修 |

## 5 修复与验证记录

见 §6（本轮 P1/P2 修复提交）。

## 6 P1/P2 修复与真机验证（2026-12-24）

- **P1**：Index.routeToPage 加 `router.getState().path` 防重（栈顶同页跳过）——
  LOGGING_OUT/CLOSED 与 waitPhoneNumber 相继路由 PAGE_LOGIN 不再双 push。
- **P2**：QrLoginPage「使用手机号登录」由 router.back() 改 pushUrl(PAGE_LOGIN)——
  冷启动 pending QR 栈（Index→QrLogin，无 LoginPage）下正确落登录页。

### 真机验证（登出态 + pending QR 恢复场景，一石二鸟）

设备重启后 TDLib 恢复 pending QR query → WAIT_OTHER_DEVICE → **直达 QR 页 ✓**（场景 3 路由
正确性顺带实证）；dumpLayout 确认页面元素唯一无重复 ✓；点「使用手机号登录」→ **LoginPage
正确出现**（pushUrl 落点 ✓）——P2 修复实证。P1 防重由「waitPhoneNumber 态下页面唯一」
旁证（未被二次 push）。proxy_light/f38_light_zoom 等深浅截图沿用上轮。

### 遗留（真人配合）

- 真实 SMS 验证码、真实扫码二次登录（P1 防重的 back 行为复验）——留用户下次登录。
