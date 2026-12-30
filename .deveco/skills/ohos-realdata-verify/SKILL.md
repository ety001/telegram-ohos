---
name: ohos-realdata-verify
description: "Use when verifying a HarmonyOS/ArkTS feature end-to-end on a real device (2in1/phone/tablet) instead of trusting a synthetic render — driving the app with uitest injection, planting deterministic debug hooks, and reading the real failure text out of TDLib/TDLib-style APIs. Covers why aboutToAppear hooks misfire, why swipe/fling injection does not scroll ArkUI lists, window-focus stealing by DevEco Studio, hilog -r losing startup logs, and how to extract sending_state.error.message."
---

# 真机端到端验收：怎么把"看起来对"变成"确实对"

合成数据只能证明**渲染器**对，证明不了**链路**对。本工程的教训是：圆形视频用合成模型渲染得像模像样，
真实消息一进来才发现写入侧 API 结构与读取侧完全不同（F09）。所以每个功能都要有一次真实数据往返。

核心思路：**用一次性调试钩子把"造数据"这一步自动化**，人只负责看结果和读日志。

## 一、调试钩子挂哪里（最容易白跑的一步）

**不要挂 `aboutToAppear` 里读 `this.chatId`。** 以 `ChatPanel` 为例：组件首次创建时
`@Prop chatId` 可能还是 `0`，真正的会话切换走 `@Watch → switchChat()`。挂在 `aboutToAppear`
里会出现"有时发得出去、有时静默不发"，且没有任何报错。

正确位置：`switchChat()` 末尾（此时 `activatedChatId` 已赋值、`chatId` 已确定）。

一次性的做法（ArkTS 里没有模块级可变全局，用 `AppStorage`）：

```ts
const flag: string = `dbg_<feature>_${this.chatId}`;   // 按会话分键，避免跨会话干扰
if (this.chatId !== 0 && !AppStorage.get<boolean>(flag)) {
  AppStorage.setOrCreate<boolean>(flag, true);
  setTimeout((): void => { this.dbgDoSomething(); }, 2000);  // 给会话加载留时间
}
```

验证完 **必须删干净**：钩子方法、`AppStorage` 键、临时 import、临时 rawfile 素材。
`grep -rn "dbg_\|Dbg" entry/src/main/ets` 应为空再提交。

## 二、测试素材怎么送进沙盒

- `hdc file send` **写不进**应用沙盒（`/data/app/el2/100/base/<bundle>/haps/entry/...` → permission denied），
  `/data/local/tmp` 里的文件**应用读不到**。别在这两条路上浪费时间。
- 可行路径：把素材放进 `entry/src/main/resources/rawfile/`，运行时用
  `resourceManager.getRawFileContentSync()` 读出，写到 `context.cacheDir` 再交给业务 API。
  验证后连同 rawfile 一起删除。
- 需要现造视频/图片时用 `ffmpeg`（本机 ffmpeg 起不来的两层原因见
  `docs/todo/F09-video-note.md` §7）。

## 三、uitest 注入的真实行为

| 动作 | 实测结论 |
|---|---|
| `uitest uiInput click <x> <y>` | 稳定可用（app 在前台且聚焦时） |
| `uitest uiInput longClick <x> <y>` | 稳定可用（2026-12-22 F23 实证：长按气泡弹出 bindContextMenu）。**此前"长按菜单不弹"的旧结论是 §十八 空 overlay 吞指针事件所致，勿再归因注入工具** |
| `uitest uiInput swipe/drag/fling` | 对本工程 ArkUI `List` **不产生滚动**（多次实测位移为 0） |
| `uitest uiInput doubleClick <x> <y>` | 点标题栏可最大化窗口，最大化后坐标按 `截图坐标 × density` 换算（本机 1.6125，约 ×3） |
| `uitest uiInput text` | 只支持中文；ASCII 走 `uinput -K -t 'text'` |
| `uitest uiInput keyEvent` | **安全红线（F40 教训）**：键事件全局生效不认窗口归属——禁发 `Alt+F4` 等窗口管理快捷键（2026-12-30 一条 `keyEvent 2045 2093` 直接关掉了用户的 DevEco Studio）；也**禁止拉起无关系统应用抢焦点**制造后台态（干扰用机且 PC 上失焦根本不触发 onBackground）。窗口三键/右键菜单/托盘点击注入不了，用 question 请用户点 |

需要"滚到底部"时，与其跟注入较劲，不如**重启 app 再进会话**（进入会话会自动定位到底部），
或用业务动作（发送一条消息）驱动列表滚动。

需要看**历史消息**（注入滚不上去）时，最省事的是临时加一行钩子把列表拉到目标位置：

```ts
setTimeout((): void => { this.scroller.scrollToIndex(0, false); }, 1500);  // 0 = 顶部
```

### hilog 持续捕获的内存红线（F30 OOM 事故）

`/data/storage/el2/base/cache` 是 **tmpfs（内存盘）**。后台挂 `hdc shell hilog > 文件`
全量流式捕获（无过滤、无轮转、无人管）跑几小时就能吃掉 **GB 级真实内存**——2026-12-30
F30 排查中两个未停的捕获累计 ~2.1GB 直接把系统顶到 OOM。规则：

- 持续捕获必须**源头过滤**（`hdc shell "hilog | grep TAG" > 文件`），只留目标行；
- 用完立即 kill 进程 + 删文件（`ps -ef | grep "hdc shell"` 核对，nohup 会脱离会话存活）；
- 预估量级：全量 hilog ≈ 每小时数 GB，任何「挂着回头再看」的做法都必须先过滤。

**别用 `uitest uiInput keyEvent 1`（BACK）当"收起弹层"**：它会把当前 app 窗口关掉/失焦，
再截图拿到的是背后别的应用（本轮踩过，误以为 app 崩了）。收起菜单用 `click` 点空白处。

## 四、窗口焦点会被抢（点击"无效"的头号原因）

DevEco Studio 与 app 抢焦点时，注入事件落到 DevEco 上，**不报错但完全无效**——表现为
"点了没反应"，很容易误判成 app 的 bug。

判别方法：`uitest dumpLayout` 拿到的树里若只有 DevEco 的按钮节点，说明 app 根本没在前台。

稳定套路：`devecocli run --skip-build` → 立刻注入点击（此时 app 刚被拉起且聚焦）；
或先点 app 窗口内部/标题栏激活，再点目标。

## 五、日志：`hilog -r` 的坑

- 在 app 启动**之前**清 buffer，启动阶段日志可能整段丢失，看到"只有 started 一行"是正常现象。
- 要读启动期日志：先启动 app，再清，再触发动作。
- 常用：`hdc shell "hilog -x | grep -E 'TAG1|TAG2' | tail -10"`；本工程 `LOG_DOMAIN=0x0012`。

## 六、失败态：把服务端错误文本挖出来

发送类失败（TDLib 的 `updateMessageSendFailed`）**只把错误塞在 message 里**，日志里什么都没有，
光看 UI 只会看到"卡在发送中/红感叹号"。定位手段：临时在消息入库处打印一次错误文本。

```ts
// MessageStore.insertMessage 起手处（临时，验证后删）
const ss = this.readRecord(message, TdField.SENDING_STATE);
if (ss !== null && ss[TdField.TYPE] === TdSendingState.FAILED) {
  const err = this.readRecord(ss, 'error');
  hilog.warn(LOG_DOMAIN, TAG, 'insertFailedMsg id=%{public}d err=%{public}s', id, err?.[TdField.MESSAGE]);
}
```

本工程实测到的两类文本（都极有信息量，别猜）：

- `IMAGE_PROCESS_FAILED`：上传成功、服务端转码/抽帧失败。
- `Need full local (or remote) file ... to be loaded`：TDLib 需要的本地文件当时不可用。
  注意：这条多见于**重试**路径（原文件已不在），容易被误当成首因。
- `Can't find real file path`：客户端在发请求前就拒了（路径不存在）——**不会创建消息、不会出现气泡**，
  所以拿它验证"失败态渲染"是拿不到的。

## 七、媒体类"投影失败"要单独立断言

媒体消息的渲染依赖"投影模型"（`VideoNoteModel.of` / `AlbumModel` / `PollModel` …）。
模型在**文件 id 为 0**（未上传/失败态）时会返回 `null`，一旦 `null` 就会掉进文本兜底
`[暂不支持的消息类型]`。所以验收要额外看一眼：**失败态/待发送态**下气泡是不是还保持媒体形态。
只看成功态会漏掉这类问题。

更狠的一层（本轮血泪）：**发送失败的媒体可能连 content 都被 TDLib 换掉**——失败的 video note 实测
变成 `messageUnsupported`（`ctype=messageUnsupported, text=0, ph=0`），类型信息在服务端已不可恢复。
所以"失败态还原成原媒体形态"这个目标本身不成立，正确做法是**媒体占位形态**
（灰底块 + 类型/不支持文案 + 红感叹号 + 可读的失败原因），并把 `messageUnsupported` 也算进占位分支。
判定方法：在失败分支临时打一行 `ctype` 日志，一眼就能看出是不是被降级了。

## 七之二、`dumpLayout` 里"节点根本不存在"= 被挤出容器

控件"看不见"有两类：绘制问题（节点在布局树里、只是透明/被遮挡）和**布局问题（节点压根没被
排进可视区，dumpLayout 里查不到）**。后者一眼就能定性，比截图猜快得多：

```
hdc shell "uitest dumpLayout -p /data/local/tmp/l.json" && hdc file recv ... 
# 在 json 里搜目标文本/按钮，若完全没有该节点 → 布局溢出，不是样式问题
```

本工程实测案例（F32）：全屏播放器的 `XComponent(SURFACE)` 用 `height('100%')` / `layoutWeight(1)`
时，surface 会把自身撑到**窗口高度**并带着父容器一起变高，把排在后面的控制区顶出窗口
（视频区 1222vp、控制区 y=1702、窗口底 1724 → 整条控制栏消失）。

规避：**XComponent 所在容器不要用百分比高度或 layoutWeight**，改用
`.onAreaChange` 拿父容器高度后显式算 `height(父高 - 顶栏 - 控制区)`（`<=0` 时给占位值），
控制区回到正常 Column 纵向排列。

## 九、输入栏/键盘注入失效，以及"看落盘数据"验证法（F22 实战）

### 9.1 `uitest uiInput text` / `inputText` 会整体失效

现象：`click` 正常（能切会话、点菜单），但 `uitest uiInput text 'abc'`、
`uitest uiInput inputText x y 'abc'`、`uitest uiInput keyEvent <keyID>` 都无法把字符写进任何
输入框（连左侧搜索框也打不进），`dumpLayout` 里的 `TextInput/TextArea` 始终是空串。
成因：应用窗口拿到了 pointer 焦点但没有输入/IME 焦点（桌面上同时开着 DevEco 时尤其容易）。

处置（按性价比排序）：

1. **别硬试键盘**。要验证"输入 → 保存 → 恢复"这类链路，改成
   「临时 AppStorage 钩子注入 inputText（`applyProgrammaticInput`）+ 验证后 `grep 钩子名` 确认为空」；
2. 要验证"落盘/加载"链路，别依赖 UI，直接**读沙盒文件**（见 9.2）；
3. 截图链路依旧是主力：像素比对（`ImageChops.difference().getbbox()`）+ dumpLayout 几何。

### 9.2 同一个文件的两条路径，以及 `aa start` 不会重启

- 应用内 `context.filesDir` 形如 `/data/storage/el2/base/haps/entry/files`；
  hdc 侧同一文件在 `/data/app/el2/100/base/<bundle>/haps/entry/files`。
  两边读写同一份数据，**hdc 侧可直接 cat / printf 覆盖**来做"预置数据"实验。
- `hdc shell aa start -b <bundle> -a EntryAbility` 在应用已运行时只会**前台化**，不会重新
  `init`；要测冷启动必须先 `hdc shell "aa force-stop <bundle>"`。
- 由此得到的强验证法：`force-stop` → 用 printf 写目标 JSON → `aa start` → 截图/dumpLayout
  确认 UI 是否按预期加载 → `cat` 回读确认没被应用写坏。

### 9.3 `preferences` 的 put/flush 在这台设备不 resolve

`@ohos.data.preferences` 的 `put().then(() => flush())` 链在不抛错的前提下**永不完成**，
落盘文件永远是初始 `'{}'`。需要持久化小配置时优先用文件 I/O：
`fileIo.openSync(path, CREATE|READ_WRITE|TRUNC)` + `writeSync(string)` + `closeSync`
（`util.TextDecoder` 解码读回），行为确定、可直接用 `cat` 验证。

### 9.4 草稿预置法：让"有文字才出现"的控件现身（F25 量发送钮实证）

发送钮（切麦克风）、菜单项等只在**输入框非空**时出现，而 TextArea 注入不聚焦（§9.1/§十六）。
绕法：直接 `printf` 覆盖沙盒 `files/drafts.json`（格式 `{"<chatId>":"<文本>"}`，F22 的键是
chatId 数字字符串）→ `aa force-stop` + `aa start` → 进会话时草稿自动恢复进输入框 →
目标控件出现，`dumpLayout`/像素量测照常做。验完把 drafts.json 写回 `{}`，别给用户留脏草稿。


## 十、`layoutWeight` / `height('100%')` 的容器测量陷阱（比 F32 更普遍）

诊断口诀：**dumpLayout 里某个本该 40~60px 的区块只有 2~3px → 它是被前面的 `layoutWeight` 子项吃掉了**。

排查矩阵（照做省半小时，每行都是一次实机试验）：

| 试验 | 若输入栏出现 | 说明 |
|---|---|---|
| 把该区块改成固定高度 | 出现 | 区块本身会渲染，是空间被抢 |
| 去掉包住 List 的 Stack（改 overlay） | 仍消失 | 不是内层 Stack |
| 关掉 `stackFromEnd(true)` | 仍消失 | 不是 List 属性 |
| 根容器 `height(实测值)` | 出现 | 根容器百分比高度解析错 |
| **根容器改 `layoutWeight(1)`** | 出现 | ✅ 正解：用父容器分配的高度 |

结论：**在"Stack 里套 Column、Column 里放 layoutWeight 子项"的结构下，百分比高度不可靠**。
让根容器 `layoutWeight(1)`、把覆盖层/浮钮全部改成 `.overlay()`（不参与测量），高度链就确定了。

## 十一、主题切换为什么"改了不生效"：ArkUI V1 属性表达式只求值一次

症状：把 `ChatUi.LIST_BG` 这类**静态 getter** 从常量改成"读全局主题态"，改主题后
`Text` 内容/`Toggle` 开关都变了（说明 build 确实重跑了），但**背景色/文字色纹丝不动**。

根因：ArkUI V1（partial update）编译期把 attribute 表达式里**不引用任何被观察状态变量**
的调用当作"静态"处理——首次创建时求值一次，后续 build 重跑也不再回写该属性。
所以 `ChatUi.X`（普通 static getter）永远拿到旧值，不参与脏检查。

三个可选解法（按代价排序）：

| 解法 | 做法 | 代价 |
|---|---|---|
| 重建页面树 | 切主题后 `router.clear()` + `replaceUrl` 回主页面 | 便宜、确定；会丢当前页面栈 |
| 双分支强制重建 | `if (rev % 2 === 0) { content() } else { content() }`（`rev` 用 `@StorageLink`） | 每页都要抽 @Builder |
| 逐属性接入 | 每个用到颜色的属性都写成 `pick(this.themeRev)` | 几百处，不现实 |

**验证手法**（判定"到底是没重建还是属性没回写"）：把 `mode + 取到的色值 + rev` 直接
`Text(...)` 打在标题上截图看——若文字是新值、界面还是旧色，就是本节的坑。

顺带：跨模块共享的全局单例不可靠（UIAbility 侧与页面侧观察到不同实例/状态），
全局态放 `AppStorage.setOrCreate/get` 最稳。

## 十二、`@Builder` 复用与 `if` 条件里的两个"点击/刷新不生效"

**坑 1：`if` 条件里直接调普通 getter → 永不重算。**
`if (this.searchText.length === 0 && ChatStore.getInstance().count() > 0)`：
后半个条件是普通函数调用，不参与脏检查，仓库变了界面也不变。
→ 把仓库数值落到 `@State` 字段（观察者回调里同步赋值），条件只读 `@State`。

**坑 2：在另一个 `@Builder` 的 `if` 分支里复用子 `@Builder`，其 `onClick` 不响应。**
实测：`chatListColumn()` 里 `if (open) { panel() } else { Column{ List{ ForEach{ chatRow(item) } } } }`，
`chatRow` 自带 `Row().onClick` 在主列表正常，在 `panel()` 的 List 里点不动（hilog 无输出）。
→ 在 `ListItem` 上补一份 `.onClick(...)` 就恢复正常；不必改子 builder。

**坑 3："选中项被立刻清掉"**：列表页常有「仓库更新时校验选中 id 仍在列表」的守卫，
把会话挪到别的 chat list（归档/文件夹）后会立刻被清空、右侧面板回空态。
→ 校验范围要覆盖该会话**可能所在的全部列表**。

## 十三、多列表（归档/文件夹）状态重建：桶必须全量重建

TDLib 的"多列表"（主列表 / chatListArchive / chatListFolder）本质是**每个 chat.positions
里并存多条 position**，同一会话可同时在多个列表，`order==0` 表示不在该列表。

踩过的坑：增量路径（`insertOrdered → insertIntoList`）里建桶，而全量重建
（`rebuildOrdered`）只对**已存在**的桶排序 → 注入/离线/首次加载时桶永远不存在，
UI 表现是"tab 切过去是空的"，但日志、数据都正常，极易误判为 UI 没刷新。

规则：**全量重建一律扫所有 chat 的 positions 现场收集三路桶，再整体替换桶 Map**；
增量路径只做"就地插入/删除"。判断标准：把桶 Map 打印出来看长度，别只看 UI。

另：查询"某会话当前是否在列表"之类校验要覆盖它可能所在的**全部**列表
（主列表 ∪ 归档 ∪ 所有文件夹），否则会话一挪走就被守卫清掉。

## 十五、`overlay` 只能挂一个；多层覆盖要合并进同一个 builder

实测：连续两个 `.overlay(a()).overlay(b())` 只有**后一个**生效（前一个整层不渲染，
且没有任何报错）。要给同一容器加第二个覆盖层，把它写进同一个 `@Builder` 里并排即可。

排查建议：`uitest dumpLayout` 找目标节点（如 `Canvas`）的 `bounds`——
组件存在就说明 builder 执行了，问题在尺寸/位置；组件不存在才是覆盖层被吞掉了。

## 八、收尾清单（对应 AGENTS.md 的归档铁律）

1. 结论与坑写进 `docs/todo/Fxx-*.md`（含失败尝试矩阵、未解决项的"下一步查什么"）。
2. 可复用的方法论追加到本 skill 或相关 skill（别新建重复的）。
3. `docs/BACKLOG.md` 状态行同步。
4. 调试脚手架全部删除，`devecocli build` 通过，脱敏扫描 CLEAN，再提交。

## 十四、ArkTS 缺能力就用 native：NAPI 桥 + 合成素材自证

`@ohos.multimedia.media` 的 ArkTS 面**没有**解封装/解码（AVDemuxer、AudioCodec 只有 C API）。
遇到这类"ArkTS 无 API"的需求，正确姿势不是改架构，而是往既有 `libtdnapi.so` 里加一个
`napi_create_async_work` 函数（线程池执行 + resolve/reject），ArkTS 侧只包一层 `Promise`。

**验证别靠真机链路**：服务端/麦克风常常不可用，用 **ffmpeg 造合成素材**把算法钉死：

```sh
ffmpeg -f lavfi -i "sine=frequency=440:duration=1" -af volume=0.05 s1.wav   # 四段不同幅度
ffmpeg -f concat -safe 0 -i list.txt -c:a aac -b:a 128k probe.m4a
```

然后**用已知规律反解输出**：波形类算法直接解码 base64 还原成 100 个 5bit 值，
与 `sqrt(幅度)*31` 的期望逐段比对（本次得到 7/17/25/31，四段吻合即算法无误）。
这比"录一段听听像不像"强得多，且不依赖网络与硬件。

素材进设备的方法：**rawfile 打包 + 启动时 `getRawFileContentSync` 写到 filesDir**。
`hdc file send` 直接推 `/data/app/el2/100/base/<bundle>/haps/entry/files/` 会被拒（sandbox）。

## 十六、注入打不进输入框/浮钮时的判别与替代（F36）

注入族补充结论（F36 实测，二轮均复现）：

| 动作 | 实测结论 |
|---|---|
| `uiInput click` 点 TextArea | **不聚焦**（dump `focused` 恒 false）→ `uiInput text` / `uinput -K -t` 键入全部落空 |
| `uiInput click/swipe` 点 List 的 overlay 按钮（如回底钮） | 不触发 onClick；同一代码路径**程序化调用生效** → 判别为注入 hit-test 送不到 overlay 节点 |

判别套路（区分「工具限制」还是「真 bug」）：把 UI 事件走的**同一函数**用临时钩子程序化调一次——
生效 = 工具限制（人工操作预期正常）；不生效 = 应用缺陷。别把注入无效直接记成应用 bug。

输入类验证的替代：注入进不去 TextArea 时，钩子 `applyProgrammaticInput(text)` +
延时 `sendCurrent()`——被测对象（发送管线/状态机/连通性）不受影响，只是绕过 IME。
滚动类验证替代见 §三（scrollToIndex 钩子）。

钩子纪律：一律 `// TODO-REMOVE-<Fxx>` 标记 + 收尾 `grep -rn TODO-REMOVE entry/src/main/ets/` 门禁零残留；
`git diff` 应只剩文档。

## 十七、"滚不动/点不进输入框"的排查入口（2026-12 实案，结论已由 §十八修正）

用户报「无法滚屏看消息和输入消息」。排查中发现**两个独立成因**，按此顺序查：

1. **DevEco Studio 窗口抢焦点**（2in1 同屏多窗）：应用在 IDE 下层时，触摸板/触摸/键盘
   全部发给 IDE——应用侧零日志。`aa start` 拉前可判别。
2. **空 overlay 吞指针事件**（真正的常驻 bug，当时拉前仍失效的原因）——见 §十八，
   凡「拉前也无效」必查空 Stack overlay。

⚠️ 当时先得出"纯焦点问题、代码零缺陷"的结论是**不完整的**：遮罩 bug 与焦点问题叠加，
只看拉前测试会误判。正确姿势：拉前复测仍失败 → 立即 dumpLayout 找空 overlay。

判别顺序（30 秒内可完成，别先翻代码）：

1. `devecocli ui window list` 看 `Focused` 列——目标应用 false 即命中本坑；
2. `hdc shell aa start -a EntryAbility -b <bundle>` 拉前，确认 Focused=true；
3. 让用户复测。仍失败再进入注入/钩子诊断。

配套诊断钩子（本轮实证有效）：

| 钩子 | 用途 |
|---|---|
| `aboutToAppear` 里 `hilog 'panel alive chat=...'` | **部署新鲜度证明**——日志出现=新版真在跑 |
| List `.onAxisEvent`（event.action/x/y/scrollStep） | 滚轮/触摸板滚动事件是否到达组件（注意 `verticalAxis` 字段不存在，用 action+x+y+scrollStep） |
| List `.onScrollStart` | 列表真的开始滚动 |
| TextArea `.onClick/.onFocus` | 输入框事件是否到达 |

**部署新鲜度大坑（本轮踩出）**：`devecocli build` 报成功后，`devecocli run --skip-build` 可能
安装的是**旧 HAP**（hilog -r 后新日志一条不出、`entry/build/.../entry-default-signed.hap`
mtime 未更新）。确诊后改用显式安装：

```sh
ls -la entry/build/default/outputs/default/entry-default-signed.hap   # 确认 mtime 是刚才
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
```

HAP 内 .abc 是压缩的，`grep 字符串` 验证不了新旧，**只信 mtime + 挂载日志**。

注入限制补充（本轮实测，与本 skill §三/§十六 一致）：`uinput -M -s`（滚轮）不送达 ArkUI List
（无任何 axis 日志）；`uinput -T` 触摸拖拽也不滚；`uitest uiInput click` 点 TextArea 不触发
onClick/聚焦。真实用户手势（触摸板/触摸屏/鼠标）在焦点正确时全部正常——注入无效永远不能
直接判成应用 bug。

## 十八、空 overlay 吞掉全部指针事件（2026-12-21 实案，血泪）

现象：聊天面板「点网址没反应、点输入框不聚焦、长按/右键无菜单、滚轮不动」，但左栏列表一切正常，
窗口焦点确认在应用上。

根因：`.overlay(builder)` 即使 builder 分支不渲染任何内容，ArkUI 也**常驻一个满尺寸空 Stack**
参与命中测试 → 盖住整个组件吞掉所有指针事件（含 axis）。dumpLayout 特征：
`Stack [组件全尺寸] children=0` 且其后的子节点收不到 touch（诊断：root 有 touch、List 无）。
**任何 .overlay() 都要按此风险审查**；修法：

1. 用「条件子节点 + `.position({x:0,y:0})` + 100% 宽高」替代 overlay（绝对定位不进布局）；
2. 需要角落浮钮时用 `Stack({alignContent}){ 主内容, if(show) 按钮 }` 包裹，勿用 overlay。

配套事实：
- **浮动窗口模式不派发 axis**：同一窗口浮动时 onAxisEvent 零回调，最大化后正常。
  2in1 用 `window.maximize()` 启动最大化可规避。
- `AxisEvent.scrollStep` 只对鼠标滚轮有效且**无方向**（触控板恒 +3）；方向/幅度用
  `getVerticalAxisValue()`（vp 带符号）。
- 内容一屏装完时「滚不动」是正确行为：先用 `scrollEdge`/dumpLayout `scrollable` 属性判别，
  验收滚动必须用长会话（可临时用 sendMessage 造消息，收尾记得删，别忘探针门禁）。
- 排查顺序（30 秒）：窗口 Focused 列 → dump 找空 Stack overlay → 再进注入/钩子诊断。
- 部署新鲜度坑见 §十七（`hdc install -r` + 挂载日志），本轮两次诊断因旧 HAP 白做。

## 十九、悬停高亮逐行残留（"斑马条"）：onMouse 的 ENTER/LEAVE 是窗口级

现象：PC 上鼠标划过消息列表，行高亮不消失、逐行累积成条纹（用户描述"斑马条"）。

根因：悬停用 `onMouse` 的 `MouseAction.ENTER_WINDOW/LEAVE_WINDOW` —— 这是**窗口级**
进入/离开事件：鼠标在窗口内从 A 行移到 B 行，A 行收不到 LEAVE → 高亮永远残留。
组件级悬停必须用 `.onHover((isHover: boolean) => ...)`（Index 会话行是对的，气泡行曾误用）。

验证手法（无需人眼）：临时 `onHover` 打日志确认成对触发（同一元素 true→false），
再 `snapshot_display` + PIL 像素采样：悬停行背景由 #0E1621 变 (28,37,46)
（#0FFFFFFF 6% 白叠加），移开后复原。注入 `uinput -M -m x1 y1 x2 y2` 可触发 hover。

## 二十、原生 cppcrash 定位：别信符号化，直接开 TDLib 日志（2026-12-21 实案）

现象：应用每次启动数秒内 `SIGABRT` 崩溃循环（`SIGABRT(SI_TKILL)`，栈全在 libtdjson 内部线程，
无 JS 栈）。符号化一度给出误导栈（OpenSSL/媒体上传），走了弯路。

**根因**：TDLib `LOG(FATAL)` 是进程级地雷——客户端可构造的非法输入（本案例：对 yet-unsent 消息
回复 → 非法 reply_to）会 abort；带毒消息持久化进 unsent 队列后，**每次启动重放 → 再次 abort**，
应用永久不可用。

**最快的定位路径（按序）**：

1. **先验符号源**：`llvm-readelf -n` 比对崩溃日志里的库哈希与本地 unstripped 副本的 BuildID。
   不一致就别符号化——两边 offsets 不匹配，全是假栈。GitHub Release 无 unstripped 时直接跳到第 2 步。
2. **给 NAPI 桥加 TDLib 日志回调**（一次性投入，永久受益）：
   `extern "C" { void td_set_log_verbosity_level(int); void td_set_log_message_callback(int, void(*)(int,const char*)); }`
   + `OH_LOG_Print` 到 hilog（CMake 需 `hilog_ndk.z`），JS 侧 `initLog(verbosity)` 常态开 1
   （WARN/ERROR/FATAL），复现时临时改 5（DEBUG 全量）。faultlog 尾部/`hilog -x | grep TdlibNative`
   直接出 fatal 原文（含 `文件:行号`，可回源码断言点）。
3. 断言源码核对：TDLib 源码树 `~/DevEco/td-src`（pin commit 与 `patches/` 一致），直接看
   `LOG(FATAL)` 条件判断客户端哪里喂了非法值。

**解砖 & 根治**：
- 解砖：补丁把 `LOG(FATAL)` 降级 `LOG(ERROR)` + 丢弃非法字段（本案例丢 reply 引用，消息照常发送）。
  本地增量重编：`ninja -C ~/DevEco/build/td-ohos-arm64 tdjson`（Cellar 里 openssl 旧版本路径缺失时，
  软链当前版本补齐即可）；产物必须 strip + 等长清洗主机路径（`sanitize_host_paths` 同款脚本）+
  `strings | grep -E '/home/|/storage/|/Users/'` 门禁 0。
- 根治：客户端拦截非法输入（UI 不给入口 + 仓库层兜底丢弃字段）。
- 补丁固化进 `patches/` 并在 README 表格登记；`libs/` 的 SHA256SUMS 同步。

**判别口诀**：cppcrash 无 JS 栈 + 每次启动必崩 = 持久化毒数据 + TDLib 断言；先开 TDLib 日志，
再谈符号化。

## 二十一、沙箱里严禁 `hdc kill/start`（会断掉本机设备通道）

2026-12-22 实案：为排查 hdc 异常执行了 `hdc kill` / `hdc start`，结果**本会话永久失去设备通道**
（`devecocli device list` / `hdc list targets` 全部 "No active devices"），后续所有真机验证被迫中断。

原因链：
1. 本机设备通道是 **DevEco Code 宿主托管的特权 hdc server**（目标 `127.0.0.1:46405` 的 daemon 仍在监听）；
2. 沙箱内 hdc 客户端无法自起 server：`libusb opendir /sys/bus/usb/devices errno=13`（无权限）、
   `bind uds addr fail ret:-13`、`open private key file failed`（依赖 `/data/hdc` 特权目录，不存在）；
3. 更有陈旧锁 `/storage/Users/currentUser/.HDCServer.pid` 挡住 start（提示 "Other instance"）。

恢复：**重启 DevEco Code**（宿主会重建特权 hdc server）。数据无损。
纪律：**不要 kill 宿主托管的 hdc**；排查设备问题先用 `devecocli device list` / `devecocli run` 的判断，
需要重启 server 时交还宿主（重启 IDE），不要在沙箱里操作。

附：同轮还遇到 PATH 前置了坏条目（`/data/storage/el1/bundle/libs/arm64/{node,python}/bin` → Permission denied），
导致 `node`/`devecocli`/`hdc` 全部 "inaccessible or not found"。规避：命令内联 PATH 前缀，
显式使用 `<hmos-clt>/node/bin` 与 `<hmos-clt>/sdk/default/openharmony/toolchains`。

补充（同轮）：环境 uid 变化后 ssh 报 `Bad owner or permissions on ~/.ssh/config`（文件属主是另一 uid，
chmod 无效——见 harmonyos-file-permission-quirks）。绕法：git 用绝对路径 +
`GIT_SSH_COMMAND="/usr/bin/ssh -F /dev/null -o IdentitiesOnly=yes -i ~/.ssh/id_ed25519"`。

## 二十二、伪造 update 注入法：无真实数据环境做 store 级视觉验收（2026-12-22 实案）

测试账号没有文件夹/归档会话/群成员等真实数据时，不用改业务代码——**伪造 TDLib update 记录走真实路由**：
`TdUpdateRouter.getInstance().dispatch(updateRecord)` 是唯一公开分发入口，路由按 `@type` 分发到
各 handler（handleChatFolders/handleChatPosition/handleChatReadInbox…），与真实推送零差异。
AppStorage 闸 + `setTimeout` 启动后延时触发，验证完按 TODO-REMOVE 纪律删净（含临时 import）。

三条铁律（本轮踩出的坑）：

1. **字段类型必须按本工程读取辅助的口味伪造**：`TdJson.readNumber` 只认 JS number，
   TDLib JSON 的 int64 字符串形式（如 order:"100"）读出来是 0——伪造记录里 `order/folder_id/chat_id`
   一律写数字字面量；`readString` 同理只认字符串。
2. **ArkTS 嵌套字面量必须提为显式变量**：`Record<string,Object>` 字面量里的属性值再嵌对象/数组
   字面量会报 `arkts-no-untyped-obj-literals` / `arkts-no-noninferrable-arr-literals`。
   先 `const listF1: Record<string,Object> = {...}` 再引用；数组同理（`Array<Object> = [f1, f2]`）。
3. **注入数据会被真实推送抹掉（注入伪影，勿误判为应用缺陷）**：真实 `updateChatLastMessage`
   等更新会整体覆写 `chat.positions`（或类似整字段赋值），注入进去的 archive/folder position
   在打开会话/发消息后瞬间消失。判据：注入数据"自己消失" + hilog 有对应真实推送 =
   伪影；真实数据不受影响（服务端每次下发都自带完整字段）。验收截图要在注入后、触发真实
   推送之前抓。

适用面：多列表桶（归档/文件夹）未读角标、tab 过滤、分页请求是否发出（读 `getChats folder=N`
日志）等 store 级视觉/链路验收。onReachEnd 类交互在数据不足一屏时不会触发——分页熔断等
路径需真实大数据，注入验证不了要如实记遗留。

## 二十三、"V1 属性静态化"页面级重建的统一配方与两个必崩写法（2026-12-22 实案）

背景见 §十一：`ChatUi.X` 这类普通 static getter 不参与脏检查，改主题后必须**整页重挂载**。
本轮做 F20 原地瞬时生效（栈保留、任意页面深度），试了三种写法，两条死路一条正解：

**❌ 写法一：公共组件 + 尾随闭包**
```
ThemeRebuild() { Column() { ...this.xxx()... } }   // 编译期报错
```
尾随闭包按 standalone function 校验（arkts-no-standalone-this），页面内容必然引用 `this`，此路不通。

**❌ 写法二：公共组件 + @Builder 方法引用（编译过、运行必崩）**
```
ThemeRebuild({ content: this.pageRoot })   // @BuilderParam
```
编译全绿，真机 jscrash：`Cannot read property bind of undefined`——@BuilderParam 在**子组件
上下文**里被调用时 `this` 为 undefined，pageRoot 内第一个 `this.xxx()` 就炸，且崩溃发生在
首帧（应用启动即死、无窗口）。**教训：编译过 ≠ 可用，凡是"页面内容走子组件 @BuilderParam"
的方案都要先真机冷启动验证再继续投入。**

**✅ 正解：if/else 写在页面自己的 build 里（skill §十一 配方 2 的落地形）**
```
build() {
  Column() {                                   // 静态根，零主题色属性
    if (this.themeRev % 2 === 0) {
      this.pageRoot()
    } else {
      this.pageRoot()
    }
  }
    .width('100%')
    .height('100%')
}

@Builder
pageRoot() { <原 build 正文原样搬入> }

@StorageLink('uiThemeRev') themeRev: number = 0;   // 真源自 AppStorage，setMode 自增
```
要点：
- 翻转由 ifElseBranchUpdateFunction 销毁旧分支整棵子树、重建新分支，token 全部重新求值；
- 页面 struct 的 @State 成员**存活**（重建的只是节点树）——实测 Index 的选中会话、右栏面板
  在重挂载后不丢；节点级状态（滚动位置等）会重置，属可接受代价；
- 12 个路由页用脚本统一机械变换（定位 `  build() {` → brace 配对找闭 → 正文搬 @Builder），
  多 struct 页面（如 MediaPage）要按 `@Entry` 注解行定位目标 build，别取文件里第一个 build；
- 脚本重排后的插入位置在 struct 声明行之后找（重排会移动行号，先插入字段再算偏移会错位）。

## 二十四、TDLib 定时消息与"服务端立即投递"判读（F14 实案）

**现象**：sendMessage + options.scheduling_state=SendAtDate(+30min) → TDLib resp 回带
scheduling_state（本地已调度）→ 数秒后消息却以 ✓ 单勾出现在普通流。

**判读**：双证据并存才是完整结论——
1. 副本气泡（创建时刻出现）：客户端泄漏伪影（updateMessageSendSucceeded 对定时创建也会到，
   不隔离就会画进普通流——已修：handleSendSettled 对 sched!=null 的消息隔离进 scheduledCache）；
2. 定时点准点开火的正身气泡（单勾）：服务端调度**工作正常**。
只有副本无正身 = 服务端没调度；只有正身 = 客户端隔离正常。别把副本误判成"调度失败"。

**坑**：TDLib 对定时创建会先后发 updateNewMessage 与 updateMessageSendSucceeded，两路径的
message **id 不同**——scheduledCache 去重按"id **或** send_date"匹配替换，按 id 去重必出双条目。

**getChatScheduledMessages 本机静默**：异步响应不可达（10s 静默）；executeSync 同请求返回
"The method can't be executed synchronously"——证明方法存在、@extra 正确。面板刷新改依赖
update 流（updateNewMessage 隔离 + updateDeleteMessages 同步清 + updateChatHasScheduledMessages
flag），API 响应仅作锦上添花。真机判定 TDLib 方法是否存在/请求是否合法：executeSync 打一次，
错误文本直接给答案（注意仅限纯内存请求）。

**子窗层注入盲区**：DatePickerDialog/TimePickerDialog 及一切 promptAction 弹窗（子窗渲染）——
uitest uiInput 与 uinput 双路点击均不可达（各按钮实测零命中）。验收用选择类交互一律改用
**内嵌组件**（DatePicker/TimePicker 组件可进 build()）+ 程序化预置（§九 草稿法/§十六 程序化输入）。

## 二十五、Promise reject 传 string 的 err.message 陷阱（F17 实案）

封装层 `reject("xxx timeout")` 传 **string**，调用方 `catch((err: Error) => err.message)`
拿到 **undefined**（string 无 message 属性）——页面只显示"失败: undefined"，真实原因（超时？
服务端拒绝原因？）全部丢失。修法：封装层统一 `reject(new Error(msg))`；Promise reject 参数
类型声明放宽（`(reason: Object) => void`）——ArkTS limited-throw 不管 reject，Error 可直接传。
判定特征：页面显示"失败: undefined" = 上游 reject 了非 Error。

## 二十六、@Builder 内 onClick「偶发」不响应（§十二坑2 补充）

坑2（builder 在 if 分支复用时 onClick 不响应）实际表现为**偶发**——同一条 F14 面板入口条
onClick 时灵时不灵（同 build 内多次点击结果不同）。修法同坑2：点击上移到 build 内固定的
wrapper 节点（`Column() { this.xxxBuilder() }.onClick(...)`）。凡 @Builder 深处（≥2 层嵌套）
的交互节点，一律 wrapper 式挂点击，别赌偶发性。
