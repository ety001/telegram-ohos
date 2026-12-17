# F30 翻译完善

> BACKLOG 条目：`F30 | 翻译完善 | tone 参数、目标语言选择器、按选中片段翻译`

## 1 本次完成

1. **目标语言选择器**：译文面板标题下加横向 chips（中文 / English / 日本語 / 한국어 / Русский / Español），
   当前语言高亮，点选即用同一原文重译（`requestTranslation(lang)`），无需回查消息。
   首次翻译的目标语言 = 上次选择（`translateTargetLang`），否则系统语言。
2. **失败态留在面板内**：原来失败直接关面板 + toast，用户失去上下文。现在面板内显示错误
   （如「操作超时」）+ **重试** 按钮，语言 chips 仍可切。
3. **tone 参数打通**：`MessageStore.translateText(text, lang, tone = '')` 已支持透传。
   **未接 UI**：1.8.63 schema 未给出 tone 的取值集合（官方注释只说"语气"），
   传错值会被服务端拒，故先保默认空串。

## 2 未做

- **按选中片段翻译**：需要气泡文本可选择（`textSelectable`）+ 取选区文本，属于文本交互子系统，
  与 F25/F10 同批处理更合适。当前只翻整条（正文或 caption）。

## 3 验收（真机）

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 面板含目标语言 chips，当前语言高亮 | ✅ 截图 oa1f.png（中文高亮） |
| 2 | 点 English → 标题变「翻译为 English」、高亮切换、重新发起翻译 | ✅ 截图 of1c.png |
| 3 | 请求失败（本环境服务端超时）时面板不关，显示错误 + 重试 | ✅ dump 到「操作超时」+「重试」两个节点 |
| 4 | 真实译文返回 | ⚠️ 无法验证：`translateText` 属服务端请求，本环境与 `searchPublicChat` 同样超时 |

## 4 备注

翻译结果取 `formattedText.text` 纯文本，**丢弃 entities**（斜体/加粗/链接样式不保留）。
如需保留，可把 entities 映射成 `RichSegment` 复用富文本渲染——另立任务。
