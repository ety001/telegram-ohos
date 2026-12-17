/**
 * 聊天顶栏「⋯」会话菜单（F03）。
 *
 * 条目与顺序对齐 tdesktop 5.7.2 `window/window_peer_menu.cpp`：
 *   顶栏 `showPeerMenu()` → `FillDialogsEntryMenu(activeChat)` → `Filler::fill()`
 *   聊天内 section=History → `fillHistoryActions()`：
 *     静音子菜单 → 查看资料 → …（论坛/管理/投票/导出/翻译聊天 未实现，不占位）→
 *     清空历史 → 删除会话（!isChannel）/ 退出群·频道（channel 且已加入）
 *
 * 静音子菜单（`menu/menu_mute.cpp: FillMuteMenu`）本期裁剪为常用时长：
 *   官方还含「选择提示音 / 关闭提示音 / 自定义时长」，依赖铃声与时长选择 UI，另立任务。
 */
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { router } from '@kit.ArkUI';
import { ChatRowModel, ChatUi } from '../pages/ChatUi';
import { ChatListStore } from '../core/ChatListStore';
import { showClearHistoryConfirm, showDeleteChatConfirm, showLeaveConfirm } from './ChatMenuConfirm';

/** 永久静音值（官方 kMuteForeverValue = TimeId 上限；sendChatNotificationSettings 同口径） */
const MUTE_FOREVER: number = 2147483647;
/** 常用静音时长（秒） */
const MUTE_PERIODS: Array<number> = [3600, 4 * 3600, 8 * 3600, 86400, MUTE_FOREVER];

/** 宿主回调（确认框/资料页需要页面上下文） */
export class ChatTopMenuHandlers {
  onOpenProfile: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  onClearHistory: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  onDelete: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  onLeave: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  /** 点击「静音」：宿主关闭主菜单、打开时长菜单（ArkUI 的 MenuItem 不支持真子菜单） */
  onMuteRequested: (item: ChatRowModel) => void = (item: ChatRowModel): void => {
  };
  /** 选定静音时长（秒；0=取消静音） */
  onMuteFor: (item: ChatRowModel, seconds: number) => void = (item: ChatRowModel, seconds: number): void => {
  };
  /** 菜单消失：宿主复位 isShow 状态 */
  onDismiss: () => void = (): void => {
  };
}

function topMenuIcon(symbol: Resource, color: string): SymbolGlyphModifier {
  return new SymbolGlyphModifier(symbol)
    .fontColor([color])
    .fontSize(18);
}

function mutePeriodLabel(seconds: number): string {
  if (seconds === MUTE_FOREVER) {
    return '永久静音';
  }
  if (seconds >= 86400) {
    return `静音 ${seconds / 86400} 天`;
  }
  return `静音 ${seconds / 3600} 小时`;
}

/** 静音时长选择（替代官方静音子菜单） */
@CustomDialog
export struct MuteDurationDialog {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  controller?: CustomDialogController;
  onPick: (seconds: number) => void = (seconds: number): void => {
  };

  @Builder
  optionRow(label: string, seconds: number) {
    Text(label)
      .fontSize(15)
      .fontColor(seconds === MUTE_FOREVER || seconds === 0 ? ChatUi.TEXT_PRIMARY : ChatUi.TEXT_PRIMARY)
      .width('100%')
      .height(44)
      .textAlign(TextAlign.Center)
      .onClick((): void => {
        this.onPick(seconds);
        this.controller?.close();
      })
  }

  build() {
    Column() {
      ForEach(MUTE_PERIODS, (seconds: number): void => {
        this.optionRow(mutePeriodLabel(seconds), seconds)
      })
    }
    .width(220)
    .backgroundColor(ChatUi.SEARCH_BG)
    .borderRadius(12)
    .clip(true)
  }
}

/**
 * 聊天顶栏会话菜单。
 * @param item 当前会话行模型（ChatUi.buildRow 生成，随仓库通知刷新）
 * @param handlers 宿主回调
 */
@Builder
export function chatTopMenuBuilder(item: ChatRowModel, handlers: ChatTopMenuHandlers) {
  Menu() {
    // 1) 静音子菜单（官方 addToggleMuteSubmenu 在 History section 首位）
    MenuItem({
      content: item.muted ? '取消静音' : '静音',
      symbolStartIcon: topMenuIcon(
        item.muted ? $r('sys.symbol.bell') : $r('sys.symbol.bell_slash'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      // 官方是二级子菜单，但 ArkUI 的 Menu 内不能再嵌 Menu（MenuItem.bindMenu 实测
      // 会让整个菜单不渲染），改为点击后弹时长选择对话框（视觉退化，已在 todo 记录）
      .onClick((): void => {
        // 已静音：官方直接取消；未静音：弹时长选择
        if (item.muted) {
          handlers.onMuteFor(item, 0);
        } else {
          handlers.onMuteRequested(item);
        }
      })
    // 2) 查看资料（官方 addInfo：self/replies/verifyCodes 不显示）
    MenuItem({
      content: item.chatKind === 'private' ? '查看资料'
        : (item.chatKind === 'channel' ? '查看频道' : '查看群组'),
      symbolStartIcon: topMenuIcon($r('sys.symbol.person_crop_circle_fill'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      .onClick((): void => {
        handlers.onOpenProfile(item);
      })
    // 3) 清空历史（官方 addClearHistory）
    MenuItem({
      content: '清空历史',
      symbolStartIcon: topMenuIcon($r('sys.symbol.arrow_counterclockwise'), ChatUi.TEXT_PRIMARY)
    })
      .contentFontColor(ChatUi.TEXT_PRIMARY)
      .onClick((): void => {
        handlers.onClearHistory(item);
      })
    // 4) 退出群/频道（官方 addLeaveChat：channel 且已加入）
    if (item.chatKind === 'group' || item.chatKind === 'channel') {
      MenuItem({
        content: item.chatKind === 'channel' ? '退出频道' : '退出群组',
        symbolStartIcon: topMenuIcon($r('sys.symbol.arrow_right_to_line'), ChatUi.BUBBLE_ERROR)
      })
        .contentFontColor(ChatUi.BUBBLE_ERROR)
        .onClick((): void => {
          handlers.onLeave(item);
        })
    }
    // 5) 删除会话（官方 addDeleteChat：非 channel；用户=删除会话 / 普通群=清空并退出）
    if (item.chatKind === 'private' || item.chatKind === 'basicGroup') {
      MenuItem({
        content: item.chatKind === 'private' ? '删除会话' : '清空并退出',
        symbolStartIcon: topMenuIcon($r('sys.symbol.trash'), ChatUi.BUBBLE_ERROR)
      })
        .contentFontColor(ChatUi.BUBBLE_ERROR)
        .onClick((): void => {
          handlers.onDelete(item);
        })
    }
  }
  .backgroundColor(ChatUi.LIST_BG)
  .radius(12)
  .onDisAppear((): void => {
    handlers.onDismiss();
  })
}

/**
 * 组装顶栏菜单的宿主回调（Index 的 md/lg 内嵌面板与 sm 的 ChatPage 共用）。
 * 动作与确认框全部走 ChatMenuConfirm / ChatListStore，宿主只需提供「打开静音时长对话框」。
 * @param ui 页面 UIContext（弹确认框用）
 * @param onOpenMuteDialog 打开静音时长选择（各页面各自的 CustomDialogController）
 */
export function buildChatTopMenuHandlers(ui: UIContext, onOpenMuteDialog: () => void): ChatTopMenuHandlers {
  const handlers: ChatTopMenuHandlers = new ChatTopMenuHandlers();
  handlers.onOpenProfile = (item: ChatRowModel): void => {
    router.pushUrl({ url: 'pages/ProfilePage', params: { 'chatId': item.chatId } as Record<string, Object> })
      .catch((): void => {
      });
  };
  handlers.onClearHistory = (item: ChatRowModel): void => {
    showClearHistoryConfirm(ui, item);
  };
  handlers.onDelete = (item: ChatRowModel): void => {
    showDeleteChatConfirm(ui, item);
  };
  handlers.onLeave = (item: ChatRowModel): void => {
    showLeaveConfirm(ui, item);
  };
  handlers.onMuteRequested = (item: ChatRowModel): void => {
    onOpenMuteDialog();
  };
  handlers.onMuteFor = (item: ChatRowModel, seconds: number): void => {
    ChatListStore.getInstance().setMuteFor(item.chatId, seconds);
  };
  return handlers;
}
