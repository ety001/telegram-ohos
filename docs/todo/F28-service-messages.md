# F28 服务消息居中样式

> BACKLOG 条目：`F28 | 服务消息居中样式 | 加入/改名等服务消息未居中化`

## 0 基线

此前所有 `message*` 服务类内容（建群、改名、加人、置顶、改主题…）都落到 `textBubble()` 的
兜底文案「[暂不支持的消息类型]」，并且带头像/气泡排版——与官方「居中灰色提示条」完全不同。

## 1 范围

- `MessageContent` 增服务类型判定与中文文案投影（`isServiceContent` / `serviceTextOf`）。
- `MessageBubble` 增 `serviceText`：非空 → 只渲染居中提示条，**不进**头像/气泡/键盘布局。
- 覆盖类型（1.8.63）：建群（basic/supergroup）、改标题、改/删头像、加成员、链接加入、
  申请加入、成员离开、升级超级群、置顶消息、自动删除设置、改主题、联系人加入、
  自定义服务动作、截图、开关禁止保存、消息过期。

## 2 官方样式（tdesktop chat.style 实证）

```
msgServicePadding: margins(12px, 3px, 12px, 4px);
msgServiceMargin:  margins(10px, 10px, 10px, 2px);
圆角：BubbleSmall/BubbleLarge（服务消息统一小圆角）
底色：msgServiceBg（略亮于聊天背景的半透明层）；文字 msgServiceFg（次要色，semibold）
```

落地：13vp medium、`ChatUi.TEXT_SECONDARY`、`#1FFFFFFF` 底、12vp 圆角、
内距 12/3/12/4、外边距 10/10/10/2、整行居中。

## 3 任务

- [x] 0. `SERVICE_TYPES` 集合 + `isServiceContent`。
- [x] 1. `serviceTextOf(message)`：按类型产出中文短句；成员名走 `UserStore.displayName`；
      拿不到专名时退化为通用句式（**不得**落到「不支持的消息」）。
- [x] 2. ChatPanel 投影 `bubble.serviceText`。
- [x] 3. MessageBubble：`serviceText` 非空 → `serviceMessage()` 居中提示条，跳过其余分支。

## 4 验收

| # | 验收项 | 方式 |
|---|---|---|
| 1 | 服务消息渲染为居中灰底圆角条，无头像/气泡 | ✅ 截图 ac1 系列（注入 `messageChatChangeTitle` → 「群组名称已改为「测试群组名称」」居中显示） |
| 2 | 普通文本/媒体消息不受影响 | ✅ 回归截图 u1.png / ab1.png |
| 3 | 文案不含「不支持的消息」 | ✅ 同上截图 |

## 5 已知偏差 / 遗留

- 验证用的是内存注入的合成服务消息（与之前 F12 同一手法），真实历史里的服务消息未逐类型点测。
- 未实现：服务消息的日期分隔联动细节、点击后的动作（官方部分服务消息可点击跳转，如置顶消息）。
- 圆角统一 12vp（官方按 BubbleSmall/BubbleLarge 取，实际差异 1~2vp 量级）。
- **重要教训**：`serviceTextOf` 最初的兜底 `return '服务消息'` 会让**所有非服务消息**都变成
  居中提示条——已在函数入口加 `SERVICE_TYPES.has(type)` 判断拦掉。新增兜底分支时务必先判类型。
