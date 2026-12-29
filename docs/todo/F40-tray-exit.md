# F40 快捷栏/托盘「退出」无效——排查闭环（2026-12-30）

> 结论先行：**未复现原报障，退出机制本身正确，无需代码改动**。
> 三条退出路径（前台快捷栏 Dock 退出 / 最小化后台态托盘退出 / X 最小化→托盘还原）
> 在脏构建与干净构建上均真机实证正常（进程 code 0 退出、保活与图标清理正确）。
> 本次实际处置：替换掉带未提交调试探针的脏构建 → 干净 HEAD 构建，并在干净构建上复验全口径。

## 1 历史时间线（四次演进，勿混淆）

| 提交 | 时间 | 内容 | 解决什么 | 遗留/复发 |
|---|---|---|---|---|
| `be8468d` | 11-12 21:10 | 窗口最小化修复：onPrepareToTerminate 防重复调用标志、改回 `minimize()`（moveWindowTo 被系统钳制）、quickOperation.abilityName 置空 | X 按钮最小化到托盘不退出、点击托盘不再弹快捷窗 | 点击托盘图标窗口不还原 |
| `7a67058` | 11-13 00:02 | 托盘行为完善：新增 **EntryAbilityStage.onPrepareTermination**（托盘/任务栏右键退出、关机分流，返回 TERMINATE_IMMEDIATELY）+ statusBarIconClick 监听 + 移除自定义「退出」菜单项（系统强制追加同名项） | 系统托盘/任务栏右键「退出」真正退出 | restore() 对最小化窗口无效 |
| `aef941f` | 11-13 00:46 | 托盘点击恢复改用 startAbility + restore()（restore 仅在最小化 + onForeground 时生效；后台先 startAbility 拉回前台再 restore） | 点托盘图标窗口还原 | —— |
| 本次 F40 | 12-30 | **零代码改动**。三路径真机取证 + 官方机制核对 + 替换脏构建 + 干净构建复验全口径 | 排查 12-25「快捷栏退出无效」报障 | 原报障未复现，判定环境/操作偶发（见 §5） |

## 2 官方机制与分流规则（文档实证，勿凭记忆）

### 2.1 三个退出入口，两条预关闭通道

来源：开发指南《应用退出（PC/2in1）》（app-stop-for-2in1）、《点击PC端应用右上角的X按钮》FAQ（faqs-ability-151）、SDK `@ohos.app.ability.AbilityStage.d.ts` / `UIAbility.d.ts` 注解（API 26 SDK 实读）。

| 入口 | 触发的预关闭通道 | 说明 |
|---|---|---|
| 窗口右上角 X | **UIAbility.onPrepareToTerminate(Async)**（同步版 API 10+） | 返回 `true` 阻止本次关闭（我们借此最小化到托盘）；返回 `false`/未实现则正常关闭 |
| 快捷栏（Dock，屏幕底部）右键退出 | **应用级预关闭**：优先 `AbilityStage.onPrepareTerminationAsync` → `onPrepareTermination`（API 15+）→ 两者均未实现才回退逐一调 UIAbility.onPrepareToTerminate | 批量退出：系统依次关闭所有窗口后进程退出 |
| 系统托盘（顶部状态栏）图标右键「退出」 | 同上（应用级预关闭） | **该「退出」项由系统自动生成，无论是否配置 statusBarGroupMenu**（statusbar-extension-guide 第 6 步原文：「无论是否配置右键菜单，系统均会自动生成一个“退出”的菜单选项，该选项不支持应用自定义」）——代码注释的说法有官方依据 |
| 关机/重启 | 应用级预关闭（响应超时会被强杀） | 同上 |

### 2.2 关键约束

- 四个预关闭回调（`onPrepareToTerminate(Async)` / `onPrepareTermination(Async)`）均要求 `ohos.permission.PREPARE_APP_TERMINATE`；`onPrepareToTerminate` 仅 2in1/平板生效。本项目 module.json5 已声明，`bm dump` 实证已装包含该权限。
- 已实现 `AbilityStage.onPrepareTermination` 时，Dock/托盘右键退出**不会再触发** UIAbility.onPrepareToTerminate（.d.ts NOTE 原文）——X 最小化拦截与真正退出天然分流，不会互相吞。
- `AbilityStage` 经 module.json5 `srcEntry` 加载（本项目 `./ets/abilitystage/EntryAbilityStage.ets`）。
- 同步实现存在时运行时先报 `[JAS935]get 'onPrepareTerminationAsync' object failed`（ERROR 级）再走同步回调——**该行是良性日志**，不是故障。
- 若应用注册了 `windowStage.on('windowStageClose')`，onPrepareToTerminate 将不再执行——本项目**有意不注册**（EntryAbility.onWindowStageCreate 注释）。

### 2.3 与 KeepAliveService 长时任务的交互

- `KeepAliveService`（M4）在 `onBackground` 申请 `TASK_KEEPING`，`onForeground`/`onDestroy` 释放，仅 `authorizationStateReady` 才申请。
- **实测（HarmonyOS 7.0.0.136, HAD-W32）**：X 最小化后约 16ms 内 onBackground 触发 → keep-alive running。即 PC 上 X 关闭（转最小化）**会**驱动 scene background → onBackground，与《应用退出（PC/2in1）》「最小化不驱动后台」的表述**不符**——以实测为准（sceneboard 日志 `requestSceneBackground` 佐证）。这意味着**最小化到托盘后长时任务在运行**，是排查「退出无效」时必须考虑的状态。
- 本次全部退出场景（含长时任务 running 中）均正常退出：长时任务不阻止应用级退出；`onDestroy` 内 stopKeepAlive + dispose 正常执行。

## 3 本次真机对照证据（hilog 全量捕获，同机 HAD-W32 7.0.0.136）

### 3.1 证据矩阵

| # | 应用状态 | 退出入口 | 结果 | 关键日志（时序完整） |
|---|---|---|---|---|
| 1 | 前台（窗口可见） | 快捷栏 Dock 右键退出 | ✅ code 0 退出 | `onPrepareTerminationAsync object failed`（良性）→ `EntryAbilityStage: onPrepareTermination` → `onBackground` → `onDestroy` → `PROCESS_KILL app exit` |
| 2 | X 最小化（onBackground，保活刚申请未落定） | 快捷栏 Dock 右键退出 | ✅ code 0 退出 | **未走 onPrepareTermination**：系统对后台应用直连 `onWindowStageDestroy`→`onDestroy`→`PROCESS_KILL`（killId=4 app exit, FOREGROUND=0）——后台态批量退出可跳过预关闭回调，结果仍正确 |
| 3 | X 最小化 + 长时任务 running | 右上角托盘右键退出 | ✅ code 0 退出 | 同 #1 完整 onPrepareTermination 链 |
| 4 | 干净构建四步复验（①X 最小化→②托盘点击还原→③再 X 最小化→④托盘右键退出） | 右上角托盘 | ✅ 全过 | `keep-alive task running`（X 后 16ms）→ `status bar icon clicked`→`startAbility`→`onForeground`→`main window restored from tray`（回前台保活即停，设计如此）→ 再 X → `keep-alive task running` → `onPrepareTermination` → `onDestroy` → `PROCESS_KILL app exit` |

### 3.2 用户实测交互形态确认（2026-12-30，用户原话归纳）

- X 点击 → 窗口最小化到底部 Dock：正常。
- **最小化态下，底部 Dock 图标右键菜单没有「退出」项**（系统行为：Dock 菜单管理窗口，最小化后无该项）；右上角托盘图标右键有系统「退出」，可用。用户确认符合预期。
- 前台态下 Dock 图标右键菜单有「退出」，点击即退（证据 #1）。

## 4 根因分析与本次实际处置

### 4.1 原报障（12-25）判定

- 同一构建（脏构建，见 §4.2）上 12-30 复测前台 Dock 退出（证据 #1）正常——**无法复现**。
- 机制层（分流规则/权限/AbilityStage 加载/长时任务交互）逐项核对 + 实证均正确。
- 最可能解释（按概率）：
  1. 用户在**最小化态**右键 Dock 图标，菜单里没有「退出」项（或点了不可用项），误记为「退出无效」；
  2. 环境偶发（系统 UI 短暂异常），重启后消失。
- 处置：不改代码。F40 的机制修复其实早在 `7a67058`（11-13）已完成并一直有效。

### 4.2 顺带发现并消除的真实风险：脏构建

排查中发现已装 HAP 虽安装时间（12-25 15:10）晚于最后代码提交（12-24 01:14），但运行日志输出 `PROBE_STEP emit loggingOut` / `probe debugEmit` 等 **HEAD 与全部 git 历史（`git -S` 全库检索为零）均不存在的字符串**——即已装包构建自**带未提交调试探针的脏工作树**（F39 排查期产物）。实测后果：02:05:12 用户在设置页**随手触发「模拟登出」**，全部 Store reset 强跳登录页。

处置：`devecocli build`（干净 HEAD）→ `hdc shell aa force-stop` → `hdc install -r entry-default-signed.hap` → 四步复验全过（证据 #4）。TDLib 会话未受探针影响（重新启动自动 `authorizationStateReady`）。

**方法论**：验证已装包与源码一致性，可用「hilog 特征字符串 → 源码 grep → `git log --all -S` 全历史检索」三步反查；安装时间戳不可信（可能装的是早期构建的旧 HAP 文件）。

## 5 防复发回归检查清单（凡改 Window / 生命周期 / 托盘 / KeepAlive 必测）

1. **X 最小化**：点 X → 窗口消失到 Dock，进程存活，`onPrepareToTerminate` 日志出现，`onBackground` 触发，`keep-alive task running`。
2. **托盘点击还原**（最小化态）：`status bar icon clicked` → `startAbility` → `onForeground` → `main window restored from tray`；还原前窗口尺寸/位置保留。
3. **托盘右键退出**（含最小化+保活 running 态）：`EntryAbilityStage: onPrepareTermination` → `onDestroy` → `PROCESS_KILL app exit`（code 0），托盘图标消失、长时任务常驻通知消失。
4. **前台 Dock 右键退出**：同上（注意后台态系统可跳过 onPrepareTermination 直连 destroy，属正常）。
5. **回归红线**：X 不得触发真实退出；托盘退出不得被 onPrepareToTerminate 吞成最小化；onDestroy 必须走到（stopKeepAlive + TdClient.dispose）。
6. **构建卫生**：装机前 `git status` 确认干净；装机后抽查一条新增日志字符串与源码逐字一致（防脏构建混装）。
7. 日志取证用 `hdc shell hilog > file` 后台持续捕获（点击前挂好），关键 TAG：`EntryAbility` / `EntryAbilityStage` / `KeepAliveService` / `AppMS PROCESS_KILL` / `appspawn exit with code`。

## 6 遗留

- 无功能遗留。Dock 最小化态菜单无「退出」为系统行为，不做应用侧补偿（用户已确认接受形态）。
- 排查期间发现 `uiInput` 不支持右键注入、Dock/托盘菜单无法自动化点击——此类验证必须人工配合（见 skill §取证配合）。
