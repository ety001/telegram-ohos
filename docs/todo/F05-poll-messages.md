# F05 投票消息（poll）

> 关联：`docs/BACKLOG.md` F05；官方参照 tdesktop 5.7.2
> `history/view/media/history_view_poll.cpp`（1621 行）+ `ui/chat/chat.style` 的 `historyPoll*` 段。
> 现状：**已完成并真机验收**（2026-12-16）。气泡渲染 + 单选/多选投票 + 创建投票表单 + 列表预览全部落地。

## 0 官方口径（实测源码值）

### 0.1 尺寸与间距（`ui/chat/chat.style: 598-648`，单位 px@1x）

| 项 | 值 |
|---|---|
| 问题字体 | semiboldFont（15px，semibold）+ `defaultTextStyle` |
| 选项文本字体 | `defaultTextStyle`（15px regular） |
| 百分比字体 | semiboldFont（15px semibold），右对齐 |
| 问题上方间距 `historyPollQuestionTop` | 7 |
| 问题与副标题间距 `historyPollSubtitleSkip` | 4 |
| 副标题行高 | `msgDateFont` 行高（13px 档） |
| 副标题与选项间距 `historyPollAnswersSkip` | 2 |
| 选项内边距 `historyPollAnswerPadding` | left 32 / top 10 / right 0 / bottom 10 |
| 选项间距 `historyPollPercentSkip` | 5（百分比与图标间距） |
| 票数行上方间距 `historyPollTotalVotesSkip` | 5 |
| 填充条 `historyPollFilling*` | 高 4 / 圆角 1 / 距底 2 / 距右 4 / 最小宽 4 |
| 单选圆 `historyPollRadio`（Radio） | 直径 18 / 描边 2 / 圆与文本间距 6.5（`skip: 65px * 0.1`） |
| 底部按钮上方 `historyPollBottomButtonTop` | 4（多选「投票」按钮） |

### 0.2 颜色（夜间主题语义）

| 元素 | 取值 |
|---|---|
| 问题文本 | `windowFg`（我们的 `ChatUi.TEXT_PRIMARY`） |
| 副标题（类型/已结束） | `msgDateFg`（入向 `DATE_TEXT_IN` / 出向 `DATE_TEXT_OUT`） |
| 百分比文本 | 同上（未选中）/ 选中项按强调 |
| 填充条 | `msgFileBg`（与文件气泡底色同族，夜间取 `#2F3F4F` 档） |
| 选中圆 | `windowBgActive`（`ChatUi.ACCENT`） |
| 未选中圆边 | `checkboxFg`（`ChatUi.ICON_FG`） |
| 测验对/错图标 | `boxTextFgGood`（绿）/ `boxTextFgError`（`ChatUi.BUBBLE_ERROR`） |

### 0.3 布局结构（`Poll::countCurrentSize`，自上而下）

```
[msgPadding.top]
questionTop 7
question（多行）
subtitleSkip 4
subtitle（类型 · 匿名/公开 · 已结束，单行 elided）+ 右侧 [倒计时 / 看解释]
answersSkip 2
answer × N  ← 每项：top 10 + 文本 + bottom 10；左侧单选圆 18；右侧百分比
totalVotesSkip 5
[bottomButton（多选「投票」）/ 票数行（msgDateFont 高）]
[msgPadding.bottom]
```

### 0.4 交互（`history_view_poll.cpp` + `api/api_polls.cpp`）

- 可投时点击选项：
  - 单选（`pollTypeRegular` 且非多选）：立即 `setPollAnswer(poll_id, [index])`
  - 多选（`allows_multiple_answers`）：本地累积选中，底部「投票」按钮一次性提交
  - 已选项再次点击 → 提交空数组（收回投票，官方同）
- `is_closed` / 已投票且单选 → 只显示结果（百分比 + 填充条），不可再点
- quiz：投票后显示对（绿 ✓）/错（红 ✕），并显示 `explanation`（若存在）
- 结果展示门控：已投票 或 已结束 → 显示百分比与填充条

## 1 本期范围

| 项 | 做 | 说明 |
|---|---|---|
| 投票消息气泡 | ✅ 问题 / 副标题 / 选项 / 单选圆 / 百分比 / 填充条 / 票数 | 按 §0 尺寸颜色 |
| 单选投票 | ✅ 点击即 `setPollAnswer` | 已选项再点 = 收回 |
| 多选投票 | ✅ 本地累积 + 底部「投票」提交 | 官方同 |
| 已结束 / 已投票结果态 | ✅ 百分比 + 填充条 + 灰化不可点 | — |
| 测验（quiz） | ✅ 对错图标 + explanation 文本 | — |
| 列表预览 | ✅ 问题文本（无则 `[投票]`） | — |
| 发送投票（自测闭环） | ✅ 附件菜单新增「投票」→ 简易表单（问题 + 2..10 选项 + 匿名 + 多选） | `inputMessagePoll` 已核实存在于 1.8.63 |
| recent voters 头像堆叠 | ❌ | 需额外 getPollVoters 拉取与头像组件，另立任务 |
| 限时投票倒计时动画 / 结果独立页（PollResultsBox） | ❌ | 非气泡内必需，另立任务 |
| 停止投票（stopPoll） | ❌ | 依赖群管理权限 UI |

## 2 任务

- [x] 2.1 `core/TdConstants.ets`：补 poll 相关 `@type`/字段常量（`pollTypeRegular`/`pollTypeQuiz`/`options`/`voter_count`/`is_chosen`/`is_being_chosen`/`total_voter_count`/`is_closed`/`is_anonymous`/`allows_multiple_answers`/`correct_option_id`/`explanation`/`close_date`/`open_period`）+ `TdReq.SET_POLL_ANSWER`/`TdReq.SEND_MESSAGE` 复用。
- [x] 2.2 新增 `core/PollModel.ets`：`PollOptionModel`（text/voterCount/chosen/beingChosen/percent/percentText/correct/wrong）+ `PollModel`（pollId/question/options/totalVoters/isClosed/isAnonymous/isQuiz/allowsMultiple/correctIndex/explanation/subtitleText/showResults/canVote/isSelectedAny/selectedIds）。
- [x] 2.3 `core/MessageContent.ets`：`pollOf(message) → PollModel | null`；预览 `POLL` 分支返回问题文本；`percent` 计算用「最大余数法」保证合计 100%（官方 `CountNicePercent`）。
- [x] 2.4 `components/MessageBubble.ets`：`MessageBubbleModel` 增加 `poll: PollModel | null` 并进 `keySuffix()`（问题/票数/选中/结束态指纹）。
- [x] 2.5 新增 `components/PollView.ets`：`@Component PollView`（@Prop poll + 回调 `onVote(optionIds)`），按 §0 渲染；多选本地 `@State pendingIds`。
- [x] 2.6 `components/ChatPanel.ets`：投票气泡接 `onVote` → `setPollAnswer`（请求带 `@extra`，失败 toast）；附件菜单新增「投票」→ 简易创建表单（问题 + 选项增删 + 匿名/多选开关）→ `sendMessage(inputMessagePoll)`。
- [x] 2.7 `core/TdConstants.ets` 补 `inputMessagePoll`/`inputPollOption`/`pollQuestion`? （1.8.63 用 `inputMessagePoll{question: formattedText, options:[inputPollOption{text: formattedText}], is_anonymous, type, allows_multiple_answers}`）。
- [x] 2.8 发送/投票后消息刷新：依赖 `updateMessageContent` 已有 handler；核对投票更新走该 update 并触发气泡重建（keySuffix 含 poll 指纹）。

## 3 验收（每条都要可观察证据）

- [x] 3.1 发送测试投票（附件 → 投票 → 2 选项）→ 气泡按 §0 渲染（问题/「匿名投票」副标题/单选圆/选项文本/时间行）
- [x] 3.2 单选点击 → 立即显示结果（100%/0% + 填充条 + 实心单选圆 + 「1 票」），`votePoll ... ok` 日志
- [x] 3.3 已投票且 `allows_revoting=false` → 选项不可再点（点击无请求日志，与官方一致；改票仅在 `allows_revoting` 时开启，走「已选项再点=提交空数组」路径）
- [x] 3.4 多选投票 → 两个选项本地同时置位，底部「投票」提交后各 100% + 「1 票」
- [x] 3.5 已投票态不可再点（同 3.3 证据）
- [ ] 3.6 测验对错图标与 explanation —— **未验证**：账号无测验消息，且 1.8.63 无「发起测验」入口（需 `inputPollTypeQuiz` + `correct_option_id`，属下一期创建投票增强）。代码路径已实现（绿 ✓ / 红 ✕ / explanation 文本），无数据可点。
- [x] 3.7 会话列表预览显示问题文本（「周末去哪」）
- [x] 3.8 sm/lg 两断点气泡不溢出（sm 用临时阈值构建验证后已还原 600vp）
- [x] 3.9 语音/文本气泡无回归（同屏共存渲染正常）
- [x] 3.10 `devecocli build` 通过、脱敏扫描 CLEAN、提交

## 4 实现要点（踩坑记录，1.8.63 实测）

| 坑 | 结论 |
|---|---|
| `poll.question` / `pollOption.text` / `poll.explanation` 类型 | **是 `formattedText` 对象**（不是字符串）；按 `.text` 取。发送侧同样用 `formattedText` |
| `poll.id` 精度 | tdjson 把超大 int64 输出成**字符串**（如 `"1234567890123456789"`）；转 number 会丢精度 → 必须原样回传 |
| `setPollAnswer` 入参 | 1.8.63 需要 **`chat_id` + `message_id` + `poll_id` + `option_ids`**；只给 `poll_id` 返回 `Message not found` |
| `inputMessagePoll.type` 类名 | 用 `inputPollTypeRegular`（读取侧是 `pollTypeRegular`，混用报 `Unknown class`） |
| 多选标记 | 在 `poll.allows_multiple_answers` / `inputMessagePoll.allows_multiple_answers`（**poll 级**，不在 type 里） |
| `poll.type` 字段 | 是字段名 `type`（对象），`@type` 只是类名 `"poll"`；曾误用 `TdField.TYPE` 取到 `"poll"` 导致多选/测验判定恒 false |

## 5 已知偏差与后续

- 气泡宽度固定 **330vp**：ArkTS 无「按文本实测宽度自适应气泡」，用百分比会塌成 0 或溢出窗口。官方为 `min(内容宽, 430)`。
- 填充条按选项百分比铺满剩余宽度（官方同），但未做官方的结果切换动画（`AnswersAnimation` 百分比/填充条缓动）。
- 底部链接未做官方「VIEW RESULTS」点击展开 `PollResultsBox` 独立结果页；当前结果直接在气泡内展示。
- 测验（quiz）创建与对错态未验证（见 3.6）；`stopPoll`、recent voters 头像、限时投票倒计时同样未做。
- 发送投票表单当前只支持普通投票（匿名/多选开关），无测验、无选项重排、无最大 10 项之外的限制提示。
