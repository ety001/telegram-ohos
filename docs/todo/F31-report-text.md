# F31 举报说明填写

> BACKLOG 条目：`F31 | 举报说明填写 | reportChatResultTextRequired 且 is_optional=false 时仅提示「暂不支持」`

## 0 背景（1.8.63 reportChat 三态）

```
reportChat(chat_id, message_ids, option_id, text) -> ReportChatResult
  reportChatResultOptionRequired  { title, options }         // 选原因
  reportChatResultTextRequired    { option_id, is_optional } // 补说明
  reportChatResultOk              {}                         // 完成
```

`is_optional=true` 时说明可空（既有实现直接带 option_id 再调一次即可）；
`is_optional=false` 时**必须**带非空 text 才有意义 —— 此前只 toast「暂不支持」。

## 1 范围

- 必填说明时弹「举报说明」弹层（标题 + 多行输入 + 取消/提交）。
- 提交 → `reportChat(chat_id, ids, option_id, text)`；空文本禁用提交；提交中防重复。
- 失败/成功均复位提交态（避免按钮卡在「提交中…」）。

## 2 任务

- [x] 0. 新增 `REPORT_TEXT_SHEET_MODE` + `reportTextInput/reportTextPending` 状态，接入统一 `sheetContent()` 分发。
- [x] 1. `requestReport(optionId, text = '')` 透传 text；`TextRequired` 且非可选 → 打开输入弹层并记住 optionId。
- [x] 2. `reportTextSheet()`：`TextArea` 120vp + 取消/提交；提交按钮按空文本/提交中变灰禁用。
- [x] 3. 成功/失败复位 `reportTextPending`。

## 3 验收

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 必填说明时弹出输入弹层（标题/占位文案/按钮齐全） | ✅ 截图 ba1.png（临时强制进入该模式渲染，验后已删除调试代码） |
| 2 | 空文本时提交按钮禁用 | ✅ 同上截图（提交按钮为暗蓝禁用态） |
| 3 | 提交后带 option_id + text 调 reportChat | ⚠️ 未真机点通：本环境 `reportChat` 属服务端请求，与 `searchPublicChat`/`callbackQuery` 同样超时，无法走完三态 |

## 4 已知偏差 / 遗留

- 无法在本环境跑完整三态（服务端请求超时）；仅验证到 UI 层与调用参数构造。
- 弹层沿用 `SheetType.CENTER` 的共享 sheet（工程约束：一个组件只能挂一个 bindSheet）。
