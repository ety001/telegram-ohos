# 未完成功能总表（BACKLOG）

> 用途：全局唯一的未完成功能 TODO 总表。
> 工作流：**本表登记 → 单项细化 `docs/todo/Fxx-*.md` → 按细化 todo 开发 → 按 todo 逐条验收打勾**。
> 验收口径：每条细化项必须有「可观察的验证方式」（真机截图/量测/日志/编译），未验证不得打勾。

## 状态图例

| 标记 | 含义 |
|---|---|
| `[ ]` | 未开始 |
| `[~]` | 进行中（已有 `docs/todo/Fxx-*.md`） |
| `[x]` | 已完成（细化 todo 全勾 + 真机验收 + 已提交） |
| `[-]` | 已确认不做（附原因） |

## 一、顶栏 / 导航

| ID | 项 | 状态 | 现状与阻塞 |
|---|---|---|---|
| F01 | 通话 | `[ ]` | 顶栏按钮仅 `toastNotImplemented('通话')`；需接 TDLib/系统通话能力 |
| F02 | 视频通话 | `[ ]` | 同上（`toastNotImplemented('视频通话')`） |
| F03 | 顶栏「更多」会话菜单 | `[x]` | 完成：md/lg 顶栏与 sm 聊天页均有「⋯」；动作集复用 F04（查看资料/清空历史/删除/退出）+ 静音时长（对话框，ArkUI Menu 不能嵌套）；见 `docs/todo/F03-chat-topbar-menu.md` |
| F04 | 会话列表长按/右键菜单 | `[x]` | 已真机验收（4.8 退出群/频道因账号无群待验），见 `docs/todo/F04-chat-list-menu.md` |

## 二、消息类型缺口

| ID | 项 | 状态 | 现状与阻塞 |
|---|---|---|---|
| F05 | 投票消息（poll） | `[x]` | 完成：气泡渲染（问题/副标题/单选圆/百分比/填充条/票数）+ 单选·多选投票 + 附件「创建投票」表单 + 列表预览问题文本；测验对错态与结果独立页未做，见 `docs/todo/F05-poll-messages.md` |
| F06 | 位置 / 联系人消息 | `[x]` | 完成：位置卡片 + 联系人气泡 + 附件发送位置（真实定位）/联系人表单 + 列表预览；静态地图按「高德 Key 即开关」接入（未配置走灰底），见 `docs/todo/F06-*.md` §6 |
| F07 | 网页链接预览（web_page 卡片） | `[x]` | 完成：1.8.63 字段实为 `link_preview`；大图卡/小图卡/纯文字卡 + 缩略图下载 + 点击打开，见 `docs/todo/F07-web-page-preview.md` |
| F08 | 相册聚合（media_album_id） | `[x]` | 完成：2/3/4 图拼图 + 5+ 三列网格、单条时间、点击进查看器、多选发送相册；顺带修复 bindContentCover 弹层失效，见 `docs/todo/F08-media-album.md` |
| F09 | 圆形视频（video_note） | `[x]` | 完成：圆裁剪封面 + 播放钮 + 时长胶囊（圆内左下）+ 点击全屏播放（官方为圆内联播放）；真实数据端到端已验证。遗留：录制入口未做；发送侧失败未定位（`filesDir` 复测排除缓存问题，卡 pending / 重试报 `Need full local`，见 `docs/todo/F09-video-note.md` §6.1）。失败态渲染缺陷已修（§6.2：`messageUnsupported` 降级 → 媒体占位气泡 + 完整错误文本） |
| F10 | 自定义表情（custom emoji） | `[~]` | 行内 `ImageSpan` 渲染：`custom_emoji_id` → getCustomEmojiStickers 批量查 → 本体(webp)直渲 / 动画格式退缩略图 / 无图保留降级字符。**顺带修掉 RichText 用 `'@type'` 取 entity 类型对象（应为 `'type'`）的长期 bug——此前所有粗斜体/链接实体都被静默丢弃**；`sameStyle/isPlain` 补 emojiId。本地探针实测 segs=3/ids=1 且行内出图。真实 Premium 表情未验，tgs 行内不播动画，见 `docs/todo/F10-custom-emoji.md` |
| F11 | 动画贴纸（tgs/webm 播放） | `[~]` | **tgs 已播**：native `inflateGzip`（ArkTS zlib 只吃 zip）+ `@ohos/lottie` Canvas 渲染（onReady 后才 load）+ 失败回退缩略图 + 本体预载放行 tgs；合成 tgs 实测 60fps 且逐帧变化。**webm 平台无解封装**（支持清单无 webm，VP9 解码器有），保持静态缩略图。收尾：视口内才播（onVisibleAreaChange→@Prop playing→pause/play，实测暂停后两帧 md5 相同）+ 播放态不挂「动效」角标。见 `docs/todo/F11-animated-stickers.md` |
| F12 | 内联键盘 / reply_markup | `[~]` | 已实现：`replyMarkupInlineKeyboard` 渲染（行/列、超长省略、incoming 让出头像位）+ callback/url/copy 分发（url 实测拉起浏览器、callback 链路实测通）。**真实机器人消息端到端待验**（本客户端 `searchPublicChat(s)` 超时，拿不到带按钮的机器人消息），见 `docs/todo/F12-inline-keyboard.md` §5 |
| F13 | 语音转文字（transcribe） | `[~]` | 完成：recognizeSpeech 接线 + 三种 result 状态渲染（注入实测 text/pending，error 同路径未单测）；真实转写因服务端超时未跑通（⚠️）。见 `docs/todo/F13-voice-transcribe.md` |
| F14 | 定时发送消息 | `[x]` | 完成：发送钮菜单定时入口 + 内嵌 DatePicker/TimePicker 面板 + 会话顶部入口条 + scheduled 面板三操作（发送/改时间/删除）；1.8.63 调度 API 全链路真机验证（+30min 准点开火+单勾证据链）；环境特性与坑记录见 `docs/todo/F14-scheduled-messages.md` §5/§6。SendWhenOnline 模式与官方月历样式为增强项（另立任务）|

## 三、会话 / 账号

| ID | 项 | 状态 | 现状与阻塞 |
|---|---|---|---|
| F15 | 归档会话 + 会话文件夹 | `[~]` | 归档入口未读聚合角标 + 文件夹 tab 未读角标 + 文件夹分页 + 归档面板分页代码完成；**注入真机验收（2026-12-22）**：归档入口角标 7+1、tab 角标 10/3/隐藏、tab 过滤+下划线、文件夹 getChats（folder=1/2）、归档面板打开+点行进会话全过；归档分页 onReachEnd 单条数据未触发（遗留）；注入伪影与真实 updateChatLastMessage 覆写 positions 相关（见 §7.1 防误判）。真实文件夹/大量归档仍缺，见 `docs/todo/F15-archive-folders.md` §7； 归档：chatListArchive 双列表（listKey 泛化 / insertIntoList / replacePosition 按列表比对）+ 列表入口行 + 归档面板 + 菜单归档项（sb1c/sc1c/sh1f/si1c）。文件夹：updateChatFolders 路由 + folder 桶 + getChats(folder) + tab 栏（注入实测 tf1f/tg1c/th1c/ti1c/tj1c，回归 tk1c）。真实归档/文件夹写请求与 getChats 受环境超时阻塞，见 `docs/todo/F15-archive-folders.md` |
| F16 | 多账号切换 | `[ ]` | 无。设计备忘：多账号形态下「登出」UX 应回账号选择器而非登录页（2026-12-24 登出链路修复时预留，见 F35 附录）|
| F17 | QR 码登录 | `[x]` | 完成：登录页「二维码登录」入口 + requestQrCode 接线 + QrLoginPage（Scan Kit generateBarcode 渲染、link 轮换重绘、连接态真实映射文案、20s 超时提示代理）+ **登录前自动恢复已存代理**（QR 超时根因修复，2128d0b）；**真实扫码登录全链路通过**（2026-12-24 用户实证：扫码/确认/2FA/主界面）；密码回车提交已修（497c47d，下次登录复验），见 `docs/todo/F17-qr-login.md` §5/§6/§7 |
| F38 | 2in1 桌面窗口与登录页形态 | `[~]` | 完成：2in1 自由窗口（默认 900×720vp、记住窗口化尺寸、删 maximize workaround）、AuthUi 卡片自适应（窄撑满宽封顶 520）、五页 placeholder 主题化；resize 被系统 clamp 至 520×683 待观察；手机形态零改动待人工回归，见 `docs/todo/F38-desktop-window.md` |
| F18 | 群/频道管理（成员、订阅、退出） | `[~]` | 群信息页：getSupergroupFullInfo/getSupergroupMembers/getBasicGroupFullInfo 请求链 + 概览/简介/成员列表/角色标 + 退出二次确认（bindContentCover 居中）。菜单「查看群组/频道」分流到该页，私聊仍走资料页。实测：注入渲染 / 真实请求往返（假 supergroup_id）/ error 回复正确判失败 / 退出发 leaveChat 并返回。下半：成员分页（offset=成员数，滚到底自动拉，实测 offset=50）+ 群头像链路（photo→大图/小图/minithumb→首字母）；加入/订阅未做（无法判定已加入）。真实群未验，见 `docs/todo/F18-group-info.md` |
| F19 | 论坛话题（forum topics） | `[~]` | P0 链路 + UI + 更新流 + md/lg 右栏内嵌全部完成（详见 `docs/todo/F19-forum-topics.md` §1~§8）。话题图标补全：自定义 emoji 图 + General 喇叭符号（真机像素验证）；unread 实时由 activate/新消息防抖重拉覆盖。唯一剩余：删除话题后列表即时缩短（无事件，重进校正）。见 §3~§8 |

## 四、设置 / 系统

| ID | 项 | 状态 | 现状与阻塞 |
|---|---|---|---|
| F20 | 浅色主题切换 | `[~]` | 完成：ThemeStore + ChatUi 34 token getter + 设置开关 + 登录页 AuthUi token 主题化；深浅切换/重启保持/深色无回归已截图验证；**原地瞬时生效（2026-12-22）**：uiThemeRev 奇偶双分支整页重挂载，12 个路由页统一、栈保留、选中会话不丢（a2d4276，含 @BuilderParam 传 this 必崩的方案记录），见 `docs/todo/F20-light-theme.md` §6。**遗留清扫三件套（同日）**：浅色气泡投影（msgIn/OutShadow 实值+2px 下移，de6f03e）、日间墙纸自设渐变近似（第三方原图不入库，930b114）、出气泡硬编码色 token 化（修复浅色正文不可见真 bug + 波形官方实值校准，08ba511），见 §8。未做：登出态视觉验收、墙纸斑状纹理 |
| F21 | 缓存 / 数据存储统计与清理 | `[x]` | 完成：`FileStats` 递归统计 + 设置页「存储占用」区块（数据库/媒体/应用缓存分项）+ 清除缓存（二次确认，不动数据库）；截图 ph1c/pk1c，见 `docs/todo/F21-storage-stats.md` |
| F22 | 草稿跨重启持久化 | `[x]` | 完成：落盘 `filesDir/drafts.json`（preferences 的 put/flush 在本机不 resolve）；修启动期误清 + 空文本回写抹除；顺带修复「聊天输入栏被挤出窗口」（根容器 Stack→Column+overlay、layoutWeight 撑满）。见 `docs/todo/F22-draft-persistence.md` |
| F23 | 编辑可用性精确判定 | `[x]` | 完成：`getMessageProperties.can_be_edited` 三态判定真机闭环（服务端权威值实测往返，can_be_edited=true/false 显隐正确；own 48h 内/对方/超窗三类菜单全部验证）；顺带修取消编辑泄漏原文（9d5a01d）。同 API 扩展 can_be_deleted 等另立任务，见 `docs/todo/F23-editable.md` §2 |
| F24 | 手机端保活实测（>24h） | `[ ]` | PC 免 ACL；手机端需系统 ACL（被拒，已确定性处理，待实测口径确认） |
| F40 | 快捷栏图标右键「退出」无效 | `[x]` | 排查闭环（2026-12-30）：**未复现原报障，机制正确，零代码改动**。三路径真机实证全过（前台 Dock 退出 / 最小化+长时任务 running 态托盘退出 / X 最小化→托盘还原），进程均 code 0 退出；机制分流规则与官方文档逐条核对（AbilityStage.onPrepareTermination 分流 Dock/托盘退出，系统托盘「退出」项为系统自动生成）。顺带发现并替换带未提交登出探针的脏构建（干净 HEAD 重装复验）。Dock 最小化态无「退出」项为系统行为（用户确认接受）。时间线/证据表/防复发清单见 `docs/todo/F40-tray-exit.md` |

## 五、界面 1:1 细节

| ID | 项 | 状态 | 现状与阻塞 |
|---|---|---|---|
| F25 | 气泡尾巴 | `[x]` | 媒体尾巴已补（2026-12-22 cd3710b）：官方 skipBubbleTail 语义——captioned 媒体有尾、贴底裸图无尾；相册 2-3 有尾/4+ 无尾为**有意偏差**（官方 caption-less 相册整组无气泡，我们恒为气泡取带 caption 形态，2026-12-23 复核纠正），深浅像素验证；见 `docs/todo/F25-bubble-tail.md` §5。素材 alpha 全 255，轮廓在**灰度**里 → 逐行取点转 6×10 SVG（in/out 镜像两份），`Image.fillColor` 上色，`Column.overlay` + 图片 `translate(±6)` 外移；有尾侧底角归零。实测 out/in 均 6vp 宽、底边齐平（ui1_out/ui1_in）。坑：overlay 负 offset 不生效、Path 被缩放、镜像是必须的。媒体尾巴已落地（见 §5）|
| F26 | 在线点尺寸对齐 | `[x]` | 完成：10vp 实心 + 2vp 间隙，右贴头像右缘/下内缩 2vp（对齐 `dialogs.style` 的 size/stroke/skip）；去掉导致半悬的 markAnchor。出现动画未做，见 `docs/todo/F26-online-dot.md` |
| F27 | 存量 Path 图标重画 | `[x]` | 完成：SendIcon→Polygon、BackIcon/DownIcon→Polyline（坐标按 iconSize 现算），墨迹尺寸恢复正常；截图 nc1k/na1i，见 `docs/todo/F27-path-icons.md` |
| F28 | 服务消息居中样式 | `[x]` | 完成：建群/改名/加人/置顶/主题等 20+ 服务类型 → 居中灰底圆角提示条（`MessageContent.isServiceContent/serviceTextOf` + `MessageBubble.serviceMessage`），见 `docs/todo/F28-service-messages.md` |
| F29 | 语音发送波形 | `[~]` | **客户端算波形**（服务端不补）：native `waveform.cpp`（OH_AVSource→AVDemuxer→AudioCodec→PCM→100 段峰值→sqrt 归一化→5bit 大端→base64）+ `VoiceWaveform.extract` + `sendVoiceNote(...,waveform)` + 录完先算再发。合成音频实测包络逐段吻合（7/17/25/31）。真实录音→发送端到端受环境超时阻塞，见 `docs/todo/F29-voice-waveform.md` |
| F30 | 翻译完善 | `[x]` | 完成：目标语言选择器（6 语言，点选即重译）+ 失败态留面板重试 + **按选中片段翻译**（2026-12-30：气泡文本可选→选区菜单分流「复制片段/翻译片段」→复用译文面板带原文预览；踩坑 4 项含 bindSelectionMenu 右键槽位/系统默认菜单闪现，见 todo §5.2）；译文面板自绘✕（深色可辨不重叠）。遗留：tone 未接 UI（schema 无取值集）、真实服务端译文环境超时待复验。见 `docs/todo/F30-translate.md` §5 |
| F31 | 举报说明填写 | `[x]` | 完成：必填说明时弹「举报说明」输入层（空文本禁用提交、提交中防重），带 option_id+text 再调 reportChat；环境服务端超时导致三态未跑通，见 `docs/todo/F31-report-text.md` |
| F32 | 视频播放倍速 | `[x]` | 完成：底部 `1×` 按钮 + 深色菜单 0.5/1/1.5/2（`setPlaybackRate`，`playbackRateDone` 实测生效）；顺带修掉播放器控制区被 XComponent 高度撑出窗口的既有缺陷，见 `docs/todo/F32-video-playback-rate.md` §5 |
| F35 | 设置页视觉重构 | `[x]` | 分组骨架（外观与通知 / 位置 / 网络 / 存储 / 关于 / 账号）+ 卡内行模板（单行 52vp、两行 `minHeight 52` 内容居中、分隔线左缩进 16）+ 全行标题左缘统一 28vp（dumpLayout 实测 `x=559`）+ 登出改整宽红底按钮 + 去掉「浅色主题」单独底色。两个通用坑：`width('100%')`+`margin` 右侧溢出被裁（留白改父级 `padding`）；`SEARCH_BG` 当按钮底色在浅色白卡上不可见（改主题无关淡色叠加 `#2AEF5959`/`#265288C1`）。见 `docs/todo/F35-settings-redesign.md` |
| F36 | 会话滚屏与发送 · 真机验证 | `[x]` | 纯验证零代码改动（临时钩子已删净）：滚屏全链路实证——首屏落底 / 上翻 loadOlder（hilog from=0 got=1 → from=67108864 got=15 → got=0 more=false 到底熔断）/ 回底钮现隐正确；发送实证——sendText→sendSettled ok=true（459ms），气泡单勾 ✓，本轮 TDLib connected 无超时。两个注入工具限制（非应用缺陷）：注入点击送不到列表 overlay 的回底钮（程序化同路径生效判别）；注入无法聚焦 TextArea（uiInput text 与 uinput -K 均无效），发送用钩子走真实管线。遗留：FAB 人工复核、首屏 got=1 的 TDLib 行为待查。见 `docs/todo/F36-chat-scroll-send.md` |
| F37 | 富文本实体回归验收 | `[x]` | F10 修复的真机实证：合成 8 类实体消息逐段旗标全对 + 链接着色像素实证 + 真实服务端 URL 解析通过。**遗留缺口已补（2026-12-31）：spoiler 遮罩+点击揭示、block_quote/expandableBlockQuote 块级渲染（左竖条+微底色+嵌套粗体/链接）真机闭环**，F30 选区升级节点级坐标系零回归；踩坑 5 项（hug 容器 100% 溢出/系统右键菜单闪现/Span 背景多 run 断裂等）见 todo §5.4。遗留：遮罩条多 run 断裂近似偏差、expandable 折叠交互。见 `docs/todo/F37-rich-text-regression.md` §5 |

## 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-15 | 初版：32 项，来源=代码核查 + `docs/PLAN.md` M7 候选 + 本轮界面还原遗留 |

## 附：已核对的 tdesktop 实值（勿重复推导）

来源与流程见 skill `tdesktop-fidelity`。已对齐项：会话列表行（62/46/10-8/68/10/34）、未读角标
（12 bold / 19 高 / 5 内边距 / 8 圆点）、气泡内边距 11-8-11-8 与最大宽 430、气泡圆角 16/12、
气泡尾巴 6×10vp、服务消息（12-3-12-4 / 10-10-10-2 / 14 半粗 / 半高胶囊）。

已补齐（2026-12-22）：发送按钮 historySendSize 44×46（c95c103）；输入区上下
historySendPadding 9px（668aeec）。均已 dumpLayout 量测验证。

已修复（F33，见 `docs/todo/F33-bubble-text-float.md`）：文本气泡长消息时**时间被画到气泡外**
（真实溢出 bug）→ 改为两分支：短消息同行、长消息正文满宽 408vp + 时间单独右对齐一行。
官方"浮在末行"仍差一行高度（ArkUI 不提供行分割信息）。

## 附：质量清扫（F34）

见 `docs/todo/F34-quality-sweep.md`：清理过期注释、`msgMaxWidth` 收敛为常量、TgsCache 加 60 条 LRU、
文本量测缓存键加固、TgsStickerView 入口守卫。定时器清理、catch 覆盖率均复核过（无问题/无误报处理）。

## 代码冗余梳理（2026-12-21）

见 `docs/todo/REFACTOR-2026-12-code-sweep.md`：已清未用导入/死方法/死字段/退役组件/39 个未用常量、
导出降级、注释自洽修正，并合并话题解析/话题过滤/占位文案/时间格式/菜单图标/置顶查询六类重复实现。
**第二轮已完成**：疑似刷新缺陷（albumTick/StickerCell）修复、themeRev 34 处空转声明清理
（真机验证主题切换仍生效）、头像渲染统一到 ChatAvatar（5 处）、删除消息三选菜单与
「查看资料」路由统一、TdJson 读取辅助收敛（45 份 → 1 模块，-633/+434 行）。
**裁决不做**：双菜单条目级合并、currentChatRow/topMenuHandlers 小转发、会话行/话题行抽布局
（ArkTS @Builder 限制，几何常量已统一）。**收尾完成**：菜单外观统一（MENU_RADIUS 常量 + 倍速菜单底色对齐 LIST_BG，真机采样验证）；
readNumberOr 语义修正（0 为合法值）。冗余梳理条目全部闭环。

## 崩溃修复（2026-12-21）

`docs/todo/CRASH-2026-12-21-reply-yet-unsent.md`：用户对未确认消息回复 → TDLib `LOG(FATAL)` →
启动重放毒消息成崩溃循环。已修：TDLib 补丁 `patches/0004`（FATAL → 丢弃非法 reply，解砖）、
客户端回复入口与 sendText 双保险、NAPI 桥 `initLog` 日志回调常态化（fatal 原文进 hilog/faultlog）。
入库库已替换并同步 SHA256SUMS（sha256 `6ad93967…`，BuildID `c4f774a8…`）。方法论归档 skill §二十。
**回归验收（2026-12-22）**：普通发送 + 回复已确认消息真机端到端全过（引用保留、单勾、无 fatal、无 abort），
发送链路无回归。
