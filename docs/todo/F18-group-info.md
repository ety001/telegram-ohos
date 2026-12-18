# F18 群/频道信息页（成员 · 简介 · 退出）

## 1 TDLib 契约（1.8.63）

```
getChat{chat_id}                        → chat.type
    chatTypeSupergroup{ supergroup_id, is_channel }
    chatTypeBasicGroup{ basic_group_id }
getSupergroupFullInfo{supergroup_id}    → member_count / description
getSupergroupMembers{supergroup_id, filter: supergroupMembersFilterRecent, offset, limit}
                                        → members[] / total_count
getBasicGroupFullInfo{basic_group_id}   → member_count / description / members[]
leaveChat{chat_id}                      → 退出（结果经 chat 列表位置/删除更新体现）
```

成员名直接从 `getSupergroupMembers` 的成员对象取 `first_name/last_name/username`，
**不依赖 UserStore**（避免异步二次刷新导致列表闪烁）；角色取 `status.@type`
（`chatMemberStatusCreator` → 群主 / `…Administrator` → 管理员）。

## 2 实现

| 文件 | 职责 |
|---|---|
| `core/GroupInfoStore.ets` | 请求链 + 快照（`GroupInfoSnapshot`）+ 观察者；`load(chatId, chat, force)` 幂等（loading/ready 不重发） |
| `pages/GroupInfoPage.ets` | 概览（首字母头像/标题/类型·成员数）→ 简介 → 成员列表 → 退出；退出走 `bindContentCover` 二次确认 |
| `pages/Index.ets` | 菜单「查看群组/查看频道」→ GroupInfoPage；私聊仍进 ProfilePage |
| `main_pages.json` | 注册 `pages/GroupInfoPage` |
| `TdConstants` | 补 `GET_SUPERGROUP_FULL_INFO / GET_SUPERGROUP_MEMBERS / GET_BASIC_GROUP_FULL_INFO` |

## 3 验收（无真实群会话，走注入 + 真实请求往返）

| # | 验收项 | 结果 |
|---|---|---|
| 1 | 页面渲染：头像/标题/「群组 · 1.2K」/简介/成员/角色标 | ✅ g1f.png（注入演示快照：5 名成员，含群主/管理员） |
| 2 | 成员数格式 ≥1000 → `1.2K` | ✅ 同上 |
| 3 | 退出二次确认框居中 + 遮罩 | ✅ g4f.png（首版**左上角弹**，已加全屏居中壳修正） |
| 4 | 确认退出 → 发 `leaveChat` 并返回 | ✅ 日志 `GroupInfoPage: leave confirmed` → `GroupInfoStore: leaveChat`，页面回到设置页（g7f.png） |
| 5 | 请求链构造正确 | ✅ 用假 chat（`chatTypeSupergroup{supergroup_id:777}`）实测：先 `getSupergroupFullInfo: supergroup=777`，成功后 `getSupergroupMembers` |
| 6 | **error 回复不得当成功** | ✅ 首版把 error 当成功（打日志 `supergroup full: members=0` 还继续请求成员）；已加 `isErrorReply()` 判定 → 现在打 `supergroup full error` 并置 error 态 |
| 7 | 真实群（取到成员/简介/退出后列表刷新） | ⚠️ 本环境无可访问群组，未端到端验证 |

## 3.1 下半：成员分页 + 群头像（同日）

- **成员分页**：快照加 `supergroupId / hasMore / loadingMore`；`loadMoreMembers(chatId)` 以
  `offset = members.length` 追加请求（`MEMBERS_PAGE_SIZE = 50`）；
  `hasMore = 本页满 50 且已取 < memberCount`；列表底部「加载更多成员」条目 `onAppear` 自动触发
  （官方无限滚动），失败则保留可点重试。
- **群头像**：`supergroupFullInfo.photo`（`chatPhoto{small,big,minithumbnail{data}}`）投影到快照，
  页面 `avatarSrc()` 按 大图就绪 > 小图就绪 > minithumbnail(base64) 选源，都没有才用首字母色块；
  下载与就绪刷新接 `FileDownloadStore` 观察者。
- 未做 `joinChat`/订阅按钮：**判断"是否已加入"需要的字段（chatPermissions / member status）
  没有真实群可对照，凭猜会做出错误按钮**，宁可先不做（见遗留）。

| # | 验收项 | 结果 |
|---|---|---|
| 8 | 滚到底触发分页且 offset 正确 | ✅ 注入 50 人 + memberCount 1240 后拖到底：日志 `getSupergroupMembers: supergroup=778 offset=50` |
| 9 | 分页失败不清空已有成员、底部保留重试 | ✅ error 回复 → `members error`，列表仍在、`hasMore` 未消费、「加载更多成员」可再点 |
| 10 | 群头像链路（真实 photo 文件） | ⚠️ 无真实群头像文件，只验了"无 photo 时回退首字母色块"路径 |

## 4 遗留

- **真实群未验**：需要账号加入任一公开群；进入后重点看 ①成员数是否等于 `member_count`
  ②成员列表是否 50 条 ③退出后列表是否消失。
- ~~成员分页：只取前 50~~ → 已做（§3.1）。
- 未做：加入/订阅按钮（`joinChat`）——**原因见 §3.1**：无法确定"是否已加入"；
  管理员操作（改标题/邀请/封禁）同理需要真实权限位对照。
- 频道文案：官方频道用「订阅者」，当前统一「成员」。
- 群头像的 `minithumbnail.data` 是 base64，直接给 `Image('data:image/jpeg;base64,…')`；
  真实群若有 GIF/动画头像需另判。
