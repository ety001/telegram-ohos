---
name: ohos-window-lifecycle-debug
description: "Use when debugging HarmonyOS PC/2in1 window lifecycle issues — 托盘/快捷栏(Dock)退出无效、X 按钮最小化、AbilityStage.onPrepareTermination vs UIAbility.onPrepareToTerminate 分流、KeepAliveService 长时任务与退出交互、验证已装包与源码一致性（脏构建反查）。Includes hard safety rules for device-side debugging (禁止 Alt+F4/全局快捷键注入、禁止拉起无关系统应用抢焦点)."
---

# PC/2in1 窗口·退出·托盘·保活排查方法论

F40（2026-12-30）全流程沉淀。排查「点退出没反应」类问题时先读本文，别从猜代码开始。

## 一、安全红线（血泪换来的，无条件遵守）

1. **禁止盲发 `Alt+F4` 或任何全局窗口管理快捷键**（`uitest uiInput keyEvent <code>` 全局生效，不认窗口归属）。F40 排查中一条 `keyEvent 2045 2093` 直接把用户的 DevEco Studio 关了。
2. **禁止拉起无关系统应用（浏览器/设置等）抢焦点**制造「后台态」——会直接干扰正在用机的用户。PC 上失焦也不触发 `onBackground`（实测），这条路还无效。
3. 需要「点 X / 右键托盘 / 点 Dock」这类**系统 UI 或窗口装饰**操作时，`uiInput` 无右键注入、窗口三键不在应用 dump 里——直接用 question 工具请用户点，别注入瞎撞。

## 二、退出机制分流表（官方文档实证，API 26 SDK .d.ts 原文核对）

| 入口 | 预关闭通道 | 备注 |
|---|---|---|
| 窗口 X | `UIAbility.onPrepareToTerminate(Async)`（仅 2in1/平板） | 返回 true 阻止关闭（最小化到托盘的实现基础） |
| Dock（底部快捷栏）右键退出 | 应用级：`AbilityStage.onPrepareTerminationAsync` → `onPrepareTermination` → 都没有才回退 UIAbility 版 | 批量关闭所有窗口后进程退出 |
| 顶部系统托盘图标右键「退出」 | 同 Dock | **该「退出」项系统自动生成**，与是否配置 `statusBarGroupMenu` 无关（statusbar-extension-guide 原文），不支持应用自定义 |
| 关机 | 应用级（超时强杀） | —— |

- 四个回调都需要 `ohos.permission.PREPARE_APP_TERMINATE`；实现了 AbilityStage 版后 Dock/托盘退出**不会再**进 UIAbility.onPrepareToTerminate（天然分流，X 拦截与真退出互不吞）。
- 运行时日志先报 `[JAS935]get 'onPrepareTerminationAsync' object failed` 再走同步回调——**良性，非故障**。
- 实现了 AbilityStage 回调还「退出无效」？按序查：① AbilityStage 是否真的被加载（srcEntry、日志 TAG 是否出现）；② 权限是否授予（`bm dump -n <bundle>`）；③ 已实现同步版时系统对**后台应用**可跳过预关闭回调直连 destroy（实测 killId=4 app exit，结果仍正确，勿误判）。

## 三、取证姿势

```sh
# 1. 点击前挂持续捕获（事后 hilog 缓冲早滚没了）
nohup sh -c 'hdc shell hilog > /tmp/f40.txt 2>&1' &
# 2. 请用户操作（question 工具），然后按 TAG 捞链路
grep -E "EntryAbilityStage|onPrepareToTerminate|keep-alive|PROCESS_KILL|exit with code" /tmp/f40.txt
```

- 完整退出链路的四个锚点：`onPrepareTermination/onPrepareToTerminate` → `onBackground` → `onDestroy` → `PROCESS_KILL app exit` + `appspawn exit with code:0`。
- 长时任务状态看 `KeepAliveService: keep-alive task running/stopped`（应用日志）；`hidumper BackgroundTaskManager` 拿不到任务列表，别浪费时间。
- **实测反常识**：HarmonyOS 7.0.0.136 (HAD-W32) 上 X 最小化会触发 `requestSceneBackground` → `onBackground`（文档说 PC 最小化不驱动后台——以实测为准）。所以「最小化到托盘」态 = 长时任务运行态，排查退出问题时不要排除保活因素（本次实证它不阻止退出，但老版本行为未验）。

## 四、脏构建反查法（安装时间戳不可信）

已装 HAP 的安装时间晚于最后代码提交 ≠ 包含 HEAD 代码（可能装的是早期构建的旧 HAP）。三步反查：

1. 从运行日志挑一条**只在源码里存在**的特征字符串 → `grep -rn` 源码；
2. 日志里有、源码里没有 → `git log --all -S "<字符串>"` 全历史检索；
3. 全历史也没有 = 脏工作树构建混入了未提交调试代码（F40 实测：F39 探针残留在已装包里，用户在设置页随手触发「模拟登出」）。

处置：干净 `devecocli build` → `hdc shell aa force-stop <bundle>` → `hdc install -r <hap>` → 人工复验。日常预防：装机前 `git status` 必须干净；装机后抽查一条新日志与源码逐字一致。

## 五、必须人工配合的场景（提前讲清，别空转）

右键菜单（Dock/托盘）、窗口三键、系统托盘图标点击——`uiInput` 全部注入不了。用 question 一次性给全步骤（①②③④编号 + 每步预期结果），用户做完对照 hilog 出证据表。示例见 `docs/todo/F40-tray-exit.md` §3。
