/**
 * 会话列表操作菜单（F04）：Index（md/lg 左栏）与 ChatPage（sm 列表页）共用一份。
 *
 * 条目与顺序对齐 tdesktop 5.7.2 `window/window_peer_menu.cpp`
 * `Filler::fillContextMenuActions()`（跳过桌面专属「新窗口」与未实现的「文件夹」「话题」）：
 *   置顶/取消置顶 → 查看资料 → 静音/取消静音 → 标为已读/标为未读
 *   → 归档/取消归档 → 清空历史 → 退出群/频道 → 删除会话
 *
 * 不可逆动作（清空历史/退出/删除）只上报宿主，由宿主弹确认框后再执行。
 */
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { ChatRowModel, ChatUi } from '../pages/ChatUi';
import { ChatListStore } from '../core/ChatListStore';

/** 宿主回调（确认框与资料页跳转需要页面上下文，故由宿主注入） */
export class ChatRowMenuHandlers {
  /** 删除会话（宿主二次确认） */
  onDelete: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  /** 清空历史（宿主二次确认） */
  onClearHistory: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  /** 退出群/频道（宿主二次确认） */
  onLeave: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  /** 查看资料（宿主跳 ProfilePage） */
  onOpenProfile: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
}

/** 菜单项前置图标（HM Symbol 18 单色，与消息菜单同规格） */
function rowMenuIcon(symbol: Resource, color: string): SymbolGlyphModifier {
  return new SymbolGlyphModifier(symbol)
    .fontColor([color])
    .fontSize(18);
}

/**
 * 会话行上下文菜单（长按 + 右键双入口）。
 * @param item 行模型（含 pinned/muted/markedAsUnread/unreadCount/chatKind）
 * @param handlers 宿主回调
 */
@Builder
export function chatRowMenuBuilder(item: ChatRowModel, handlers: ChatRowMenuHandlers) {
  Menu() {
    MenuItem({
      content: item.pinned ? '取消置顶' : '置顶',
      symbolStartIcon: rowMenuIcon(
        item.pinned ? $r('sys.symbol.pin_slash') : $r('sys.symbol.pin'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      .onClick((): void => {
        ChatListStore.getInstance().togglePinned(item.chatId);
      })
    // 归档 / 取消归档（F15）：官方顺序在「查看资料」之后、静音之前
    MenuItem({
      content: ChatListStore.getInstance().isArchived(item.chatId) ? '取消归档' : '归档',
      symbolStartIcon: rowMenuIcon($r('sys.symbol.archivebox'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      .onClick((): void => {
        ChatListStore.getInstance().setArchived(item.chatId, !ChatListStore.getInstance().isArchived(item.chatId));
      })
    MenuItem({
      content: '查看资料',
      symbolStartIcon: rowMenuIcon($r('sys.symbol.person_crop_circle_fill'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      .onClick((): void => {
        handlers.onOpenProfile(item);
      })
    MenuItem({
      content: item.muted ? '取消静音' : '静音',
      symbolStartIcon: rowMenuIcon(
        item.muted ? $r('sys.symbol.bell') : $r('sys.symbol.bell_slash'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      .onClick((): void => {
        ChatListStore.getInstance().setMuted(item.chatId, !item.muted);
      })
    if (item.markedAsUnread || item.unreadCount > 0) {
      MenuItem({
        content: '标为已读',
        symbolStartIcon: rowMenuIcon($r('sys.symbol.checkmark_circle'), ChatUi.TEXT_PRIMARY)
      })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          ChatListStore.getInstance().setMarkedAsUnread(item.chatId, false);
        })
    } else {
      MenuItem({
        content: '标为未读',
        symbolStartIcon: rowMenuIcon($r('sys.symbol.envelope'), ChatUi.TEXT_PRIMARY)
      })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          ChatListStore.getInstance().setMarkedAsUnread(item.chatId, true);
        })
    }
    MenuItem({
      content: '清空历史',
      symbolStartIcon: rowMenuIcon($r('sys.symbol.arrow_counterclockwise'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      .onClick((): void => {
        handlers.onClearHistory(item);
      })
    // 官方 addLeaveChat()：仅 supergroup/channel 且已加入 → 超级群「退出群组」/ 广播「退出频道」
    if (item.chatKind === 'group' || item.chatKind === 'channel') {
      MenuItem({
        content: item.chatKind === 'channel' ? '退出频道' : '退出群组',
        symbolStartIcon: rowMenuIcon($r('sys.symbol.arrow_right_to_line'), ChatUi.BUBBLE_ERROR)
      })
        .contentFontColor(ChatUi.BUBBLE_ERROR)
        .onClick((): void => {
          handlers.onLeave(item);
        })
    }
    // 官方 addDeleteChat()：peer 非 channel 才出现——用户「删除会话」/ 普通群「清空并退出」
    if (item.chatKind === 'private' || item.chatKind === 'basicGroup') {
      MenuItem({
        content: item.chatKind === 'private' ? '删除会话' : '清空并退出',
        symbolStartIcon: rowMenuIcon($r('sys.symbol.trash'), ChatUi.BUBBLE_ERROR)
      })
        .contentFontColor(ChatUi.BUBBLE_ERROR)
        .onClick((): void => {
          if (item.chatKind === 'private') {
            handlers.onDelete(item);
          } else {
            handlers.onLeave(item);
          }
        })
    }
  }
  // 应用为固定深色视觉，Menu 默认底色跟随系统会跳浅色——显式对齐列表底色
  .backgroundColor(ChatUi.LIST_BG)
  .radius(12)
}
