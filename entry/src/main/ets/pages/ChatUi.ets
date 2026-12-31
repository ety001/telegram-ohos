/**
 * 聊天相关页面共享视觉常量与小工具（M2）：会话列表列 / 聊天页复用。
 * 与登录流程页 AuthUi 平行的暗色系配色（Telegram 风格深蓝）。
 */
import { ChatListStore } from '../core/ChatListStore';
import { TimeFormat } from '../core/TimeFormat';
import { TdField } from '../core/TdConstants';
import { MessageContent } from '../core/MessageContent';
import { DraftStore } from '../core/DraftStore';
import { ThemeStore } from '../core/ThemeStore';
import { TdJson } from '../core/TdJson';

/** 会话行视图模型：由 TDLib chat 对象按需投影（仅可见行构建，千级列表零全量构建开销） */
export class ChatRowModel {
  chatId: number = 0;
  title: string = '';
  preview: string = '';
  timeText: string = '';
  unreadText: string = '';
  pinned: boolean = false;
  /** 免打扰中（notification_settings.mute_for > 0；行标记 + 未读角标置灰 + 菜单文案用） */
  muted: boolean = false;
  /** 本地草稿文本（M6-1，DraftStore；非空时行预览显示红「草稿」前缀，优先级最高） */
  draftLocal: string = '';
  /** 云端草稿文本（M6-1，chat.draft_message；本地为空时显示灰「草稿」前缀） */
  draftCloud: string = '';
  // ---------------- 头像与在线（M6-4） ----------------
  /** 头像小图 file id（0 = 无头像） */
  avatarFileId: number = 0;
  /** 头像 minithumbnail 裸 base64 */
  avatarMini: string = '';
  /** 私聊在线（绿点） */
  online: boolean = false;
  // ---------------- 会话菜单（F04） ----------------
  /** 标为未读中（chat.is_marked_as_unread） */
  markedAsUnread: boolean = false;
  /** 未读数（菜单「标为已读」显隐） */
  unreadCount: number = 0;
  /** 会话类型：private / group / channel（「退出群/频道」显隐与确认文案） */
  chatKind: string = 'private';
  /**
   * 展示内容签名（F04 修复）：LazyForEach 的 key = chatId+sig。
   * 仅用 chatId 作 key 时，数据变化只触发节点「移动」而不重建内容，
   * 导致置顶标记/静音标记/菜单文案在切换后不刷新。签名变化 → key 变化 → 该行重建。
   */
  sig: string = '';
}

export class ChatUi {
  // ---------------- 配色（对齐 tdesktop v7.4.3 官方 Night palette，规格见
  // tmp/tdesktop-theme-spec.md；键名注释即官方 palette 键） ----------------
  static get NAV_BG(): string { return ThemeStore.pick('NAV_BG', '#17212B'); } // windowBg
  static get LIST_BG(): string { return ThemeStore.pick('LIST_BG', '#17212B'); } // windowBg
  static get CHAT_BG(): string { return ThemeStore.pick('CHAT_BG', '#0E1621'); } // 聊天区底（实测 Night 窗口聊天列 rgb(14,22,33)）
  static get SEARCH_BG(): string { return ThemeStore.pick('SEARCH_BG', '#242F3D'); } // 搜索框实测 rgb(36,47,61)（windowBgOver）
  static get INPUT_BG(): string { return ThemeStore.pick('INPUT_BG', '#17212B'); } // historyComposeAreaBg（平贴，非浮卡）
  static get ACCENT(): string { return ThemeStore.pick('ACCENT', '#5288C1'); } // windowBgActive（发送图标/主按钮）
  /** F37 剧透遮罩底（windowFg 低透明叠加，深浅主题下与气泡底色均可辨；点击揭示） */
  static get SPOILER_BG(): string { return ThemeStore.pick('SPOILER_BG', '#2EFFFFFF'); }
  /** F37 引用块微底色（比气泡底微亮的整块底，衬左竖条） */
  static get QUOTE_BG(): string { return ThemeStore.pick('QUOTE_BG', '#14FFFFFF'); }
  static get TEXT_PRIMARY(): string { return ThemeStore.pick('TEXT_PRIMARY', '#F5F5F5'); } // windowFg
  static get TEXT_SECONDARY(): string { return ThemeStore.pick('TEXT_SECONDARY', '#708499'); } // windowSubTextFg
  static get ICON_FG(): string { return ThemeStore.pick('ICON_FG', '#6C7883'); } // 顶栏/输入区图标实测色（windowSubTextFg 图标档）
  static get ROW_PRESSED_BG(): string { return ThemeStore.pick('ROW_PRESSED_BG', '#24303D'); } // windowBgRipple
  /** 会话行选中底（dialogsBgActive，实测桌面前台会话行 rgb(43,82,120)） */
  static get LIST_ROW_ACTIVE(): string { return ThemeStore.pick('LIST_ROW_ACTIVE', '#2B5278'); }
  /** 会话行悬停底（dialogsBgOver） */
  static get LIST_ROW_HOVER(): string { return ThemeStore.pick('LIST_ROW_HOVER', '#202B36'); }
  static get BADGE_BG(): string { return ThemeStore.pick('BADGE_BG', '#4082BC'); } // 未读角标（dialogs palette）
  static get BADGE_MUTED_BG(): string { return ThemeStore.pick('BADGE_MUTED_BG', '#3E546A'); } // 静音未读角标
  /** 本地草稿前缀色（Telegram 语义：未发送内容警示红） */
  static get DRAFT_LOCAL(): string { return ThemeStore.pick('DRAFT_LOCAL', '#E17076'); }
  /** 跳转高亮背景（M6-2/5：引用条/搜索结果跳转目标短暂强调） */
  static get HIGHLIGHT_BG(): string { return ThemeStore.pick('HIGHLIGHT_BG', '#332E70A5'); } // msgOutBgSelected 20% 透明叠加
  // 消息气泡（msgInBg/msgOutBg，Night palette:256/258）
  static get BUBBLE_IN(): string { return ThemeStore.pick('BUBBLE_IN', '#182533'); }
  static get BUBBLE_OUT(): string { return ThemeStore.pick('BUBBLE_OUT', '#2B5278'); }
  static get BUBBLE_ERROR(): string { return ThemeStore.pick('BUBBLE_ERROR', '#EF5959'); } // windowTextFgError
  // 气泡投影（F20 日间：day-base msgInShadow #748ea229 / msgOutShadow #3ac3461d；官方形态为
  // msgShadow=2px 无模糊硬投影，正下方偏移——ArkUI 以 shadow(radius:2, offsetY:2) 近似落地
  // （radius:0 不渲染，见 F20 §8）。Night 下官方 alpha=00 无投影，回退全透明色保持属性静态）
  static get BUBBLE_SHADOW_IN(): string { return ThemeStore.pick('BUBBLE_SHADOW_IN', '#00000000'); }
  static get BUBBLE_SHADOW_OUT(): string { return ThemeStore.pick('BUBBLE_SHADOW_OUT', '#00000000'); }
  // 日间聊天区墙纸（F20：官方 day-base background.jpg 为 512×512 柔和多色渐变——取样
  // TL 橄榄黄 ≈#C9D18D / 中部薄荷绿 ≈#87B489 / BR 奶油白 ≈#D3D9B7。版权约束：第三方墙纸
  // 原图不入库，改用自设色标的双停点渐变近似（RightBottom 主轴，布局自设计非官方复刻）。
  // 深色回退双停点同色 = 原平铺观感）
  static readonly WALLPAPER_DARK: Array<[string, number]> = [['#0E1621', 0.0], ['#0E1621', 1.0]];
  static readonly WALLPAPER_LIGHT: Array<[string, number]> =
    [['#CBD594', 0.0], ['#9FBE97', 0.4], ['#D9DCC2', 0.78], ['#E3E4CE', 1.0]];
  static wallpaperColors(): Array<[string, number]> {
    return ThemeStore.getInstance().isLight() ? ChatUi.WALLPAPER_LIGHT : ChatUi.WALLPAPER_DARK;
  }
  // 气泡内时间文字（msgInDateFg/msgOutDateFg palette:270/272）
  static get DATE_TEXT_IN(): string { return ThemeStore.pick('DATE_TEXT_IN', '#6D7F8F'); }
  static get DATE_TEXT_OUT(): string { return ThemeStore.pick('DATE_TEXT_OUT', '#7DA8D3'); }
  // out 气泡内正文/墨迹（historyTextOutFg：Night=#E4ECF2 浅色字，day=windowFg 黑字——
  // 原硬编码 '#E4ECF2' 在日间浅绿气泡上不可见，F20 清扫项）
  static get BUBBLE_TEXT_OUT(): string { return ThemeStore.pick('BUBBLE_TEXT_OUT', '#E4ECF2'); }
  // 语音波形（msgWaveformIn/OutActive·Inactive 官方两主题实值；原 out 侧 #62B2FD/#4B7FB3
  // 为非官方近似，一并校准。day: inActive=windowBgActive inInactive=#d4dee6 out=#5ebd66/#ade3ae）
  static get WAVE_IN_ACTIVE(): string { return ThemeStore.pick('WAVE_IN_ACTIVE', '#549CD7'); }
  static get WAVE_IN_INACTIVE(): string { return ThemeStore.pick('WAVE_IN_INACTIVE', '#4C5661'); }
  static get WAVE_OUT_ACTIVE(): string { return ThemeStore.pick('WAVE_OUT_ACTIVE', '#FFFFFF'); }
  static get WAVE_OUT_INACTIVE(): string { return ThemeStore.pick('WAVE_OUT_INACTIVE', '#FFFFFF2D'); }
  // service 文本（转发标签等，msgInServiceFg/msgOutServiceFg palette:262/264）
  static get SERVICE_TEXT_IN(): string { return ThemeStore.pick('SERVICE_TEXT_IN', '#71BAFA'); }
  static get SERVICE_TEXT_OUT(): string { return ThemeStore.pick('SERVICE_TEXT_OUT', '#90CAFF'); }
  // 链接色（historyLinkInFg/OutFg palette:193/195）
  static get LINK_IN(): string { return ThemeStore.pick('LINK_IN', '#70BAF5'); }
  static get LINK_OUT(): string { return ThemeStore.pick('LINK_OUT', '#83CAFF'); }
  // 在线状态文字/绿点（windowActiveTextFg #6ab3f3 语义；绿点沿用系统绿系）
  static get ONLINE_FG(): string { return ThemeStore.pick('ONLINE_FG', '#6AB3F3'); }
  static get ONLINE_DOT(): string { return ThemeStore.pick('ONLINE_DOT', '#85DE85'); } // peer2 NameFg 绿
  // 会话列表行细分色（dialogs palette：dialogsTextFg/dialogsDateFg/dialogsTextFgService）
  static get LIST_PREVIEW(): string { return ThemeStore.pick('LIST_PREVIEW', '#7F91A4'); }
  static get LIST_TIME(): string { return ThemeStore.pick('LIST_TIME', '#8696A8'); }
  static get LIST_SERVICE(): string { return ThemeStore.pick('LIST_SERVICE', '#73B9F5'); }
  static get POLL_BAR(): string { return ThemeStore.pick('POLL_BAR', '#2F3F4F'); } // 投票填充条 / 位置卡片底图占位（msgFileBg 夜间档）
  static get DIVIDER(): string { return ThemeStore.pick('DIVIDER', '#2F3F4F'); } // 气泡内分隔线（历史页按钮行上下描边）
  // 顶栏状态行（historyStatusFg=windowSubTextFg / typing online=windowActiveTextFg）
  static get STATUS_FG(): string { return ThemeStore.pick('STATUS_FG', '#708499'); }
  // 回复/置顶条底（historyPinnedBg）
  static get PINNED_BG(): string { return ThemeStore.pick('PINNED_BG', '#1B2734'); }

  /**
   * 群聊发送者昵称色板（historyPeer1..8NameFg，Night palette:218-239；
   * 着色算法 = bareId % 7 → map{0,7,4,1,6,3,5} → palette 1..8，chat_style.cpp:1496-1505）
   */
  /** 菜单（会话行/顶栏/消息/附件/倍速）圆角：tdesktop Menu radius 12 */
  static readonly MENU_RADIUS: number = 12;
  static readonly PEER_NAME_COLORS: Array<string> = [
    '#FB6169', '#85DE85', '#F3BC5C', '#65BDF3',
    '#B48BF2', '#FF5694', '#62D4E3', '#FAA357'
  ];
  /** 头像底色板（historyPeer1..8UserpicBg，palette:220-241；与昵称同 index 规则） */
  static readonly AVATAR_COLORS: Array<string> = [
    '#FF845E', '#9AD164', '#E5CA77', '#5CAFFA',
    '#B694F9', '#FF8AAC', '#5BCBE3', '#FEBB5B'
  ];

  /** 官方着色算法：id % 7 → map{0,7,4,1,6,3,5} → 色板 0..7（tdesktop DecideColorIndex） */
  private static readonly COLOR_INDEX_MAP: Array<number> = [0, 7, 4, 1, 6, 3, 5];

  static peerColorIndex(id: number): number {
    const bare: number = id < 0 ? -id : id;
    const colorIndex: number = bare % 7;
    return ChatUi.COLOR_INDEX_MAP[colorIndex];
  }

  /** 群聊发送者昵称色（官方 NameFg 色板 + DecideColorIndex 规则） */
  static peerNameColor(id: number): string {
    return ChatUi.PEER_NAME_COLORS[ChatUi.peerColorIndex(id)];
  }

  /** 头像颜色：chatId/userId 按 id%7 官方映射取色板（负值取绝对值，稳定可复现） */
  static avatarColor(chatId: number): string {
    return ChatUi.AVATAR_COLORS[ChatUi.peerColorIndex(chatId)];
  }

  /** 头像首字母：标题首个码点（含 CJK/emoji 取整字），空标题回退 fallback（默认 #） */
  static avatarLetter(title: string, fallback: string = '#'): string {
    if (title.length === 0) {
      return fallback;
    }
    const codePoint: number | undefined = title.codePointAt(0);
    if (codePoint === undefined) {
      return fallback;
    }
    return String.fromCodePoint(codePoint).toUpperCase();
  }

  /** TDLib chat 对象 → 会话行视图模型（原对象不变更，纯投影） */
  /** 行内容签名：仅纳入会渲染/影响菜单的字段，用于 LazyForEach key */
  private static rowSignature(row: ChatRowModel): string {
    const flags: string =
      `${row.pinned ? 1 : 0}${row.muted ? 1 : 0}${row.online ? 1 : 0}${row.markedAsUnread ? 1 : 0}`;
    return `${row.title}|${row.preview}|${row.timeText}|${row.unreadText}|${flags}` +
      `|${row.unreadCount}|${row.chatKind}|${row.draftLocal.length}|${row.draftCloud.length}` +
      `|${row.avatarFileId}|${row.avatarMini.length}`;
  }

  static buildRow(chat: Record<string, Object>): ChatRowModel {
    const row: ChatRowModel = new ChatRowModel();
    const idObj: Object | undefined = chat[TdField.ID];
    if (typeof idObj === 'number') {
      row.chatId = idObj;
    }
    const titleObj: Object | undefined = chat[TdField.TITLE];
    if (typeof titleObj === 'string') {
      row.title = titleObj;
    }
    const lastMessage: Record<string, Object> | null = TdJson.asRecord(chat[TdField.LAST_MESSAGE]);
    if (lastMessage !== null) {
      row.preview = MessageContent.previewTextOf(lastMessage);
      const dateObj: Object | undefined = lastMessage[TdField.DATE];
      if (typeof dateObj === 'number') {
        row.timeText = TimeFormat.formatChatListTime(dateObj, Date.now());
      }
    }
    const unreadObj: Object | undefined = chat[TdField.UNREAD_COUNT];
    if (typeof unreadObj === 'number' && unreadObj > 0) {
      row.unreadText = unreadObj > 99 ? '99+' : `${unreadObj}`;
    }
    row.pinned = ChatListStore.getInstance().isPinned(row.chatId);
    row.muted = ChatListStore.getInstance().isMuted(row.chatId);
    row.markedAsUnread = ChatListStore.getInstance().isMarkedAsUnread(row.chatId);
    row.unreadCount = ChatListStore.getInstance().unreadCount(row.chatId);
    row.chatKind = ChatListStore.getInstance().chatKind(row.chatId);
    // 草稿（M6-1）：本地草稿优先（红前缀），其次云端草稿（灰前缀）；均无走 last_message 预览
    row.draftLocal = DraftStore.getInstance().draftOf(row.chatId);
    if (row.draftLocal.length === 0) {
      row.draftCloud = ChatUi.cloudDraftText(chat);
    }
    // 头像与在线（M6-4）
    row.avatarFileId = ChatListStore.getInstance().getAvatarFileId(row.chatId);
    row.avatarMini = ChatListStore.getInstance().getAvatarMini(row.chatId);
    row.online = ChatListStore.getInstance().isOnline(row.chatId);
    row.sig = ChatUi.rowSignature(row);
    return row;
  }

  /**
   * 云端草稿文本提取（M6-1）：chat.draft_message.input_message_text.text——
   * 1.8.63 draftMessage 字段名即 input_message_text（类型 InputMessageContent，纯文本草稿
   * 恒为 inputMessageText{text:formattedText{text}}）；draft_message 可为 null。
   */
  private static cloudDraftText(chat: Record<string, Object>): string {
    const draft: Record<string, Object> | null = TdJson.asRecord(chat[TdField.DRAFT_MESSAGE]);
    if (draft === null) {
      return '';
    }
    const inputContent: Record<string, Object> | null = TdJson.asRecord(draft[TdField.DRAFT_INPUT_CONTENT]);
    if (inputContent === null) {
      return '';
    }
    const formatted: Record<string, Object> | null = TdJson.asRecord(inputContent[TdField.TEXT]);
    if (formatted === null) {
      return '';
    }
    const text: Object | undefined = formatted[TdField.TEXT];
    return typeof text === 'string' ? text : '';
  }

}

/**
 * PC（md/lg）形态布局规格令牌，对齐 Telegram Desktop v5.7.2 官方 style 文件实值：
 * - 会话列表行：Telegram/SourceFiles/dialogs/dialogs.style（defaultDialogRow）
 *      height 62 / padding margins(10,8,10,8) / photoSize 46 / nameLeft 68 / nameTop 10 / textTop 34
 *      dialogsDateFont 13px、dialogsUnreadHeight 19px、dialogsUnreadPadding 5px、dialogsUnreadFont 12px bold
 * - 列表列宽：window.style columnMinimalWidthLeft 260 / dialogsWithChatWidthRatio 默认 0.3125
 *   （实测 1200/1500/1806 宽窗口分界 378/472/567 三点线性吻合）
 * 配色不在此处——仍走 ChatUi 的 tdesktop Night palette。单位：vp/fp（1vp ≡ 官方 1px @100% 缩放）。
 * 移动端（sm）形态暂不对齐，维持既有视觉。
 */
export class ChatMetrics {
  /** 消息气泡最大宽：tdesktop chat.style msgMaxWidth 430 */
  static readonly MSG_MAX_WIDTH: number = 430;
  /** 气泡内正文可用宽：430 - msgPadding 左右各 11 */
  static readonly MSG_TEXT_MAX_WIDTH: number = 408;
  // ---------------- 会话列表行（defaultDialogRow） ----------------
  /** 行高 dialogsRowHeight = 62 */
  static readonly ROW_HEIGHT: number = 62;
  /** 头像 photoSize = 46 */
  static readonly ROW_AVATAR: number = 46;
  /** 行内边距水平 padding.left/right = 10 */
  static readonly ROW_PAD_H: number = 10;
  /** 头像距行顶 padding.top = 8 */
  static readonly ROW_AVATAR_TOP: number = 8;
  /** 文字列起点 nameLeft/textLeft = 68 → 头像右缘 56 + 12 */
  static readonly ROW_TEXT_SKIP: number = 12;
  /** 标题行顶 nameTop = 10 */
  static readonly ROW_NAME_TOP: number = 10;
  /** 预览行顶 textTop = 34（= 标题行底 28 + 6） */
  static readonly ROW_TEXT_TOP: number = 34;
  /** 标题行盒高（34 - 10 - 6 间距） */
  static readonly ROW_NAME_HEIGHT: number = 18;
  /** 标题字号：semiboldFont 14 */
  static readonly ROW_TITLE_FONT: number = 14;
  /** 预览字号：normalFont 14 */
  static readonly ROW_SUBTITLE_FONT: number = 14;
  /** 时间字号 dialogsDateFont = 13 */
  static readonly ROW_TIME_FONT: number = 13;
  /** 未读角标：dialogsUnreadHeight 19 / 半径 9.5 / 内边距 5 / 字 12 bold */
  static readonly BADGE_HEIGHT: number = 19;
  static readonly BADGE_MIN_WIDTH: number = 19;
  static readonly BADGE_RADIUS: number = 9.5;
  static readonly BADGE_PAD_H: number = 5;
  /** 标为未读圆点：dialogs.style unreadMarkDiameter 8px（BadgesForUnread: marks==1 且无计数 → 只画点） */
  static readonly BADGE_DOT: number = 8;
  static readonly BADGE_FONT: number = 12;
  // ---------------- 列表列 ----------------
  /** 列表列宽比例（dialogsWithChatWidthRatio 默认值，实测三点拟合 0.3125） */
  static readonly LIST_WIDTH_RATIO: number = 0.3125;
  /** 列表列最小宽 columnMinimalWidthLeft = 260 */
  static readonly LIST_MIN_WIDTH: number = 260;
  /** 单栏折叠阈值：columnMinimalWidthLeft + columnMinimalWidthMain = 260 + 380 */
  /** 行不设胶囊圆角（桌面端行底色铺满整行） */
  static readonly ROW_PILL_RADIUS: number = 0;
  /** 列表两侧无留白（桌面端行/搜索框贴列边） */
  static readonly LIST_SIDE_INSET: number = 0;
  /** 列表顶栏高（菜单按钮 + 搜索框所在行；实测内容 32~85） */
  static readonly TOP_BAR_HEIGHT: number = 54;
  /** 搜索框高（实测 35，顶栏内垂直居中） */
  static readonly SEARCH_HEIGHT: number = 35;
  /** 搜索框半径（胶囊 35/2） */
  static readonly SEARCH_RADIUS: number = 17.5;
  /** 搜索框左起点（菜单按钮区宽，实测胶囊 x 从 66 开始） */
  static readonly SEARCH_LEFT: number = 66;
  /** 搜索框距列右缘（实测 567-552 = 15） */
  static readonly SEARCH_RIGHT: number = 15;
  /** 菜单按钮（汉堡）图标宽 22 / 条高 2 / 条间距 5 */
  static readonly MENU_ICON_W: number = 22;
  static readonly MENU_BAR_H: number = 2;
  static readonly MENU_BAR_GAP: number = 5;
}
