/**
 * 会话危险动作二次确认（F03 抽出，F04/顶栏菜单共用）。
 *
 * 为什么要抽：会话列表长按菜单（Index）与聊天顶栏「⋯」菜单（Index 内聊天面板）
 * 触发同一组不可逆动作，文案与分支必须逐字一致（官方 lng_box_delete /
 * lng_box_delete_group / lng_profile_clear_history / lng_profile_clear_and_exit）。
 *
 * 分叉依据与 F04 相同（chatKind 四态 private / basicGroup / group / channel）：
 * - 删除会话：仅 private（文案「删除会话」）与 basicGroup（文案「清空并退出」）
 * - 退出：仅 group（超级群「退出群组」）/channel（广播「退出频道」）
 */
import { ChatListStore } from '../core/ChatListStore';
import { ChatRowModel, ChatUi } from '../pages/ChatUi';

/** 清空历史（会话保留） */
export function showClearHistoryConfirm(ui: UIContext, item: ChatRowModel): void {
  ui.showAlertDialog({
    title: '清空历史',
    message: `确定清空与「${item.title}」的全部聊天记录？会话将保留。`,
    autoCancel: true,
    primaryButton: {
      value: '取消',
      action: (): void => {
      }
    },
    secondaryButton: {
      value: '清空',
      fontColor: ChatUi.BUBBLE_ERROR,
      action: (): void => {
        ChatListStore.getInstance().clearHistory(item.chatId);
      }
    }
  });
}

/** 退出群/频道（普通群在此前先清历史，对齐官方 DeleteAndLeaveHandler） */
export function showLeaveConfirm(ui: UIContext, item: ChatRowModel): void {
  const what: string = item.chatKind === 'channel' ? '频道' : '群组';
  ui.showAlertDialog({
    title: `退出${what}`,
    message: `确定退出「${item.title}」？退出后将不再接收该${what}的消息。`,
    autoCancel: true,
    primaryButton: {
      value: '取消',
      action: (): void => {
      }
    },
    secondaryButton: {
      value: '退出',
      fontColor: ChatUi.BUBBLE_ERROR,
      action: (): void => {
        if (item.chatKind === 'basicGroup') {
          ChatListStore.getInstance().clearHistory(item.chatId);
        }
        ChatListStore.getInstance().leaveChat(item.chatId);
      }
    }
  });
}

/** 删除会话（私聊删除对话 / 普通群清空并退出） */
export function showDeleteChatConfirm(ui: UIContext, item: ChatRowModel): void {
  const isPrivate: boolean = item.chatKind === 'private';
  ui.showAlertDialog({
    title: isPrivate ? '删除会话' : '清空并退出',
    message: isPrivate
      ? `确定删除与「${item.title}」的全部聊天记录？`
      : `确定清空并退出「${item.title}」？该会话的全部消息将被删除，群聊将对所有成员生效。`,
    autoCancel: true,
    primaryButton: {
      value: '取消',
      action: (): void => {
      }
    },
    secondaryButton: {
      value: isPrivate ? '删除' : '清空并退出',
      fontColor: ChatUi.BUBBLE_ERROR,
      action: (): void => {
        if (isPrivate) {
          ChatListStore.getInstance().deleteChat(item.chatId);
        } else {
          ChatListStore.getInstance().clearHistory(item.chatId);
          ChatListStore.getInstance().leaveChat(item.chatId);
        }
      }
    }
  });
}
