# F17 QR 码登录

> BACKLOG 条目：`F17 | QR 码登录 | [ ] 仅手机号 + 验证码 + 2FA`

## 0 官方交互形态

tdesktop 登录页：手机号输入旁「Log in via QR code」链接 → QR 页（白卡居中 QR 图 +
「Log in by phone」返回链接 + 说明文案）→ 手机 Telegram 扫码 → 确认 → 本端登录完成。
QR 的 tg:// link 会频繁轮换（安全），轮换时整图重绘。

## 1 TDLib 链路（1.8.63 schema 实证，td-src@f06b0bac6）

| 用途 | API（td_api.tl 行号） |
|---|---|
| 请求 QR 登录 | `requestQrCodeAuthentication other_user_ids:vector<int53> = Ok`（:10630）——仅在 waitPhoneNumber（或 waitPremiumPurchase/waitEmailAddress/waitCode/waitRegistration/waitPassword 且无 pending query）态可调 |
| QR 态 | `authorizationStateWaitOtherDeviceConfirmation link:string`（:183）——link 为 tg:// URL，**会被服务端频繁更新**（每次更新=同一 AuthorizationState 重发，rawState.link 换新） |
| 成功 | 状态机正常推进：waitOtherDeviceConfirmation → ready（无密码账号）或 → waitPassword（有 2FA）——既有 Index 路由已覆盖 |

现有代码已把 WAIT_OTHER_DEVICE 透传为 `AppAuthState.WAIT_OTHER_DEVICE`（AuthService:162），
rawState 原样携带 link——只差 UI 与入口。

## 2 QR 生成（鸿蒙系统 API 实证）

**Scan Kit `generateBarcode.createBarcode`**（`@hms.core.scan.generateBarcode`，since 11；
经 `@kit.ScanKit` 导出）：

```ts
generateBarcode.createBarcode(content: string, {
  scanType: scanCore.ScanType.QR_CODE,  // scanCore.d.ts:140 QR_CODE = 11
  height: px, width: px
}): Promise<image.PixelMap>
```

返回 PixelMap 直接喂 ArkUI `Image()`。无需自实现 QR 编码器（任务规则满足：系统 API 优先）。

## 3 实现设计

- **AuthService.requestQrCode()**：`sendAction({['@type']: 'requestQrCodeAuthentication', 'other_user_ids': []}, 'qr')`——错误经既有 dispatchActionReply 透传。
- **入口**：LoginPage 加「二维码登录」链接（官方位置：提交按钮下方）→ 调 requestQrCode()；
  错误 → errorText（如"已有待处理的登录请求"重复点击场景）。
- **路由**：Index `handleAuthRoute` 新增 `case AuthStateType.WAIT_OTHER_DEVICE → pages/QrLoginPage`
  （lastRoutedState 同态防重天然适配 link 轮换——同态不重复路由，页面自订观察者吃新 link）。
- **QrLoginPage**（新页，main_pages.json 注册）：
  - `AuthService.onAuthState` 订阅：WAIT_OTHER_DEVICE → `rawState['link']` →
    createBarcode → `@State qrPixelMap` → `Image(qrPixelMap)` 渲染；每次 link 更新重生成重绘 ✓。
  - 成功路径：零额外接线——状态迁移后 Index 既有路由接管（READY 清栈回主页 / WAIT_PASSWORD
    推 PasswordPage ✓ 自动）。
  - 失败/过期态：link 轮换即刷新（无独立过期 UI）；「使用手机号登录」= `router.back()` 回
    LoginPage（状态仍 waitOtherDevice；此时提交手机号若 TDLib 拒绝会经 errorText 透传——
    官方同款语义）。
- **主题**：AuthUi token；QR 卡片固定白底（QR 扫描物理需求，黑白码对比度与主题无关，注释说明）。

## 4 验收边界与方式

| # | 项 | 方式 |
|---|---|---|
| 1 | QR 渲染链路（generateBarcode → PixelMap → Image） | ✅ 可自动：debug 门控预置测试 link 渲染截图（不动登录状态机），验收后删钩子 |
| 2 | 状态机接线（requestQr → WAIT_OTHER_DEVICE → QrLoginPage 路由） | 代码就绪；**当前环境已登录，触发 waitPhoneNumber 需真实登出（会丢会话，不执行）** → 待人工：登出后走 QR 入口观察路由 |
| 3 | link 轮换重绘 | 代码就绪（observer 每次重发重生成）；人工复核 |
| 4 | 真实扫码登录 | 人工步骤：另一已登录 Telegram 设备扫 QR → 确认 → 本端进主界面 |
| 5 | 深浅两主题 | ✅ 截图 |

## 5 验收记录

（实现后填写）

## 5 验收记录（2026-12-23，c9d077c）

| # | 项 | 结果 |
|---|---|---|
| 1 | QR 渲染链路（generateBarcode→PixelMap→Image） | ✅ 临时直载 QR 页 + 测试 link（AppStorage 不可外写，改 loadContent 直载法）：qr_dark.png/qr_light.png 白底黑码定位角完整、可扫 |
| 2 | 深浅主题 | ✅ qr_dark.png（深卡白字）与 qr_light.png（浅卡黑字）双色截图；QR 卡片固定白底（扫描物理需求）|
| 3 | 状态机接线（requestQr → WAIT_OTHER_DEVICE → QrLoginPage 路由） | ✅ 代码就绪：Index handleAuthRoute 新增 WAIT_OTHER_DEVICE case（同态防重天然适配 link 轮换）；AuthService.requestQrCode 走既有 sendAction 错误透传 |
| 4 | link 轮换重绘 | ✅ 代码就绪：页面 onAuthState 观察者每次该态到达重新 createBarcode |
| 5 | 真实扫码登录 | ⏳ 人工步骤：①登出当前会话 ②登录页点「二维码登录」③QR 页出现轮换 QR ④手机 Telegram 扫码确认 ⑤本端自动进主界面（有 2FA 则先进密码页）|

## 6 验收环境限制说明

当前环境已登录真实账号——触发 waitPhoneNumber 需真实登出（会丢会话，F20 先例不执行）。
QR 渲染链路用「loadContent 直载 QR 页 + 预置测试 link」替代验证（验收后 loadContent 与
预置 link 钩子均已还原删除，grep TODO-REMOVE 零残留）。generateBarcode 系统组件
（@kit.ScanKit，since 11）在本 SDK/HMS 层实证可用，无需自实现编码器。

## 6 用户复测修复（2026-12-23 晚，6e9707a）

用户复测两问题（ProxyPage/QR 入口），已修：

1. **ProxyPage 输入框 placeholder 黑色**：上次 placeholderColor 是逐输入框设置（非全局），
   ProxyPage 五框漏了——本轮全工程 TextInput 审计补齐（placeholderColor + INPUT_BORDER 凹底
   描边对齐登录页形态）；深浅双主题截图验证 ✓（proxy_dark/proxy_light——深浅均浅灰/中灰可读）。
2. **「二维码登录」点击无反应（主因=形态缺陷）**：原实现等 WAIT_OTHER_DEVICE 到达才路由，
   未连 TDLib 时永远无反应。改官方同款：**点击立即进 QR 页**，页内显示「连接 TDLib 中…」；
   20s 无 link → 超时提示「请检查网络或先配置代理」。真机验证：未连 TDLib 点击 → 立即进 QR
   页显示连接中 ✓（qr_connecting.png，日志 requestQrCode sent + connectionState Connecting）。
   用户配好 SOCKS5 localhost:1081 连通后 link 到达自动出码（待用户复测）。
3. **连通测试按钮隐形**：底色 CARD_BG 语义改页面底后按钮与页面同色 → 改官方 secondary
   button 形态（透明底+ACCENT 描边+ACCENT 文字），与保存并应用主按钮形成主次对比；深浅
   截图 ✓（proxy_dark/proxy_light）。

附：AuthService.sendAction 的 reject 统一改 new Error(msg)（原 reject string 导致调用方
err.message=undefined——"请求失败: undefined" 即此）。同批修：设置页登出钮 wrapper 挂点击
（e5b090e，见 F35 附录）。

## 7 真机出码与代理恢复链路修复（2026-12-23 深夜，2128d0b）

用户怀疑 QR 超时因未用代理，外部实证：SOCKS5 localhost:1081 访问 api.telegram.org=302（2.5s）
代理路径正常 → 定位到应用侧。链路核查：saveAndApply→applyProxy(addProxy+enable) 落 TDLib ✓，
但 **启动恢复链路缺失**（getProxy 仅 ProxyPage 表单回填调用，登录前 TDLib 实例从未应用代理）
→ QR 流程直连挂起 → 20s 超时。根因确认。

### 修复（2128d0b）

- AuthService.start()：自动恢复已存代理（getProxy→非 null→applyProxy=addProxy+enable）——
  官方桌面同款行为（登录前配置对所有连接生效）；addProxy(enable) 后 TDLib 网络层自动按新
  代理重连，晚于连接开始亦生效。日志 'restore saved proxy (enable)' ✓ 启动实证。
- updateConnectionState 常驻路由 → AppStorage 'tdConnectionState'；QrLoginPage @StorageLink
  镜像 + connectingLabel() 映射真实连接态文案（经代理连接/等待网络/连接中/同步中）。

### 真机验收（出码 + 轮换）

| # | 项 | 结果 |
|---|---|---|
| 1 | 代理启动恢复 | ✅ hilog 'restore saved proxy (enable)' 启动即达 |
| 2 | QR 真实出码 | ✅ qr_live.png：完整 QR 白卡（经 SOCKS5 生成 login token → link 到达）|
| 3 | link 轮换重绘 | ✅ 30s 前后图案指纹 9a41d2→d4d744 完全变化（重绘生效）|
| 4 | 连接态真实映射 | ✅ connectionState Connecting 日志 + 文案映射接线 |

### 待人工（用户扫码）→ 已完成 ✅

**真实扫码登录 ✅（2026-12-24 用户实证）**：扫码 → 另一设备确认 → 2FA 密码 → 主界面，
全链路通过。
- 唯一缺陷：密码页 TextInput 无回车接线（回车无响应，只能点按钮）——已修
  （497c47d：Password/Verify/Credentials 三页补 enterKeyType+onSubmit 接 submit）；
  端到端复验留待下次登录（真机已装 497c47d 构建应用）
- 已登录态下 QR 页不可达（路由仅在未登录流程）——符合官方语义（已登录无需 QR）
