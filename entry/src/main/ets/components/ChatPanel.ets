/**
 * 聊天区可嵌入组件（M3，PLAN §4 组件化）：
 * md/lg 断点由 Index 聊天区内嵌，sm 断点由 ChatPage 内嵌——同一份消息流 + 输入区三形态复用。
 * 页面只保留顶栏与参数传递，本组件自治消息数据（内部接 MessageStore 单例）。
 * M3-media：buildBubble 媒体投影（MessageContent 提取 + FileDownloadStore 状态种子）+
 * 全屏媒体覆盖层（bindContentCover：图片 pinch 预览 / AVPlayer 视频播放）。
 * M5：messageText/caption 富文本切片投影（RichText.parse，entities 按 UTF-16 code unit）。
 *
 * 消息流实现选型：
 * - 数组按时间升序渲染（旧→新，新消息在底部），不用 List 反转——ArkUI List 无 reversed 属性，
 *   倒序数组 + 反向滚动语义（sticking to bottom / 顶部锚定）均需手工补偿，正序 + scrollToIndex 最稳；
 * - 上翻分页：onReachStart（顶部）触发 loadOlder，MessageStore 按 from_message_id=最旧消息拉取；
 *   头部插入后按原首可见条目锚定回滚位置（防跳屏）；
 * - 按天分组头：dayKey（当天零点）变化处插入，文案 TimeFormat.formatDayLabel（今天/昨天/星期/日期）；
 * - ForEach（非 LazyForEach）：单会话常驻消息量有限（分页按需拉取），M3 先保证正确性，
 *   千级历史内存优化（LazyForEach + 精确 diff 通知）挂 M5 打磨。
 *
 * 生命周期：aboutToAppear 注册观察 + activateChat（openChat + 首屏拉取 + viewMessages 已读上报），
 * aboutToDisappear 注销 + deactivateChat（closeChat）。@Prop chatId 变化（Index 切换会话）经 @Watch
 * 平滑换会话（deactivate 旧 → activate 新），组件不重建。
 */
import { MessageStore, MessageStoreObserver } from '../core/MessageStore';
import { TimeFormat } from '../core/TimeFormat';
import { TdField, TdMessageContent, TdSendingState, TdType, TdReq , TdUpdate} from '../core/TdConstants';
import { RichSegment, RichText } from '../core/RichText';
import { ChatUi } from '../pages/ChatUi';
import { MessageBubble, MessageBubbleModel, BubbleSendState } from './MessageBubble';
import { showDeleteMessagesMenu } from './ChatMenuConfirm';
import { menuIconModifier } from './MenuIcons';
import { InlineKeyboardModel, BotButton, BotButtonKind, CallbackAnswer } from '../core/InlineKeyboardModel';
import { LinkLauncher } from '../core/LinkLauncher';
import { PollModel } from '../core/PollModel';
import { AlbumItem } from '../core/AlbumModel';
import { VideoNoteModel } from '../core/VideoNoteModel';
import { MessageContent, MediaKind, PhotoInfo, VideoInfo, DocumentInfo, VoiceInfo, AudioInfo, AnimationInfo, StickerInfo, ReplyRef } from '../core/MessageContent';
import { FileDownloadStore, DownloadPriority } from '../core/FileDownloadStore';
import { NotificationService } from '../core/NotificationService';
import { DraftStore } from '../core/DraftStore';
import { ChatListStore, ChatListObserver } from '../core/ChatListStore';
import { UserStore } from '../core/UserStore';
import { AuthService, AppAuthState } from '../core/AuthService';
import { picker, fileUri } from '@kit.CoreFileKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { i18n } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { KeyCode } from '@kit.InputKit';
import { promptAction } from '@kit.ArkUI';
import { abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { geoLocationManager } from '@kit.LocationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { VideoPlayCover } from './MediaOverlays';
import { MediaViewer, ViewerPhoto } from './MediaViewer';
import { ForwardPicker } from './ForwardPicker';
import { SendIcon, CloseIcon, DownIcon, CalendarIcon, SymbolIcon } from './Icons';
import { VoiceNoteRecorder, VoiceRecorderState, VoiceRecording } from '../core/VoiceNoteRecorder';
import { VoiceWaveform } from '../core/VoiceWaveform';
import { InputPanel, PanelKind } from './InputPanel';
import { StickerStore } from '../core/StickerStore';
import { TdClient } from '../tdlib/TdClient';
import { TdUpdateRouter } from '../core/TdUpdateRouter';
import { TdJson } from '../core/TdJson';

/** 全屏媒体覆盖层类型（'' = 关闭） */
class OverlayKind {
  static readonly NONE: string = '';
  static readonly PHOTO: string = 'photo';
  static readonly VIDEO: string = 'video';
  static readonly FORWARD: string = 'forward';
}

/** 消息分组时间窗（UI 打磨）：同发送者间隔 <10min 归同组 */
const GROUP_WINDOW_SECONDS: number = 600;

/** 两气泡是否可归同组（senderKey 相同 + 正向间隔 < 窗口；a 在前 b 在后） */
function sameGroupable(a: MessageBubbleModel | null, b: MessageBubbleModel | null): boolean {
  if (a === null || b === null) {
    return false;
  }
  const gap: number = b.dateSeconds - a.dateSeconds;
  return a.senderKey === b.senderKey && gap >= 0 && gap < GROUP_WINDOW_SECONDS;
}

/** 会话内搜索命中条目（M6-5；点击跳转定位） */
class SearchHit {
  messageId: number = 0;
  preview: string = '';
  timeText: string = '';
  isOutgoing: boolean = false;
}

/** 底部弹层模式（单 bindSheet 共用） */
const REPORT_SHEET_MODE: string = 'report';
const TRANSLATE_SHEET_MODE: string = 'translate';
/** F14 定时消息面板 */
const SCHEDULED_SHEET_MODE: string = 'scheduled';
/** F14 定时选择面板（内嵌 DatePicker/TimePicker——dialog 注入不可穿透，见 F14 §5） */
const SCHEDULED_PICK_SHEET_MODE: string = 'schedule-pick';
/** F30：目标语言预设（码, 显示名）——对齐 tdesktop 翻译「常用目标语言」的精简集 */
const TRANSLATE_LANGS: Array<Array<string>> = [
  ['zh', '中文'],
  ['en', 'English'],
  ['ja', '日本語'],
  ['ko', '한국어'],
  ['ru', 'Русский'],
  ['es', 'Español']
];
const POLL_SHEET_MODE: string = 'createPoll';
const CONTACT_SHEET_MODE: string = 'sendContact';
/** F31：举报说明填写弹层（reportChatResultTextRequired 且 is_optional=false） */
const REPORT_TEXT_SHEET_MODE: string = 'reportText'; // F05：创建投票表单（与举报/译文共用 bindSheet）

/** 举报原因项（reportOption：id 为 bytes，JSON 下即 base64 串） */
class ReportOptionItem {
  id: string = '';
  text: string = '';
}

/** 消息流条目：分组头 / 未读分隔条 / 气泡（单类 + isHeader/isDivider 区分） */
class ChatEntryModel {
  isHeader: boolean = false;
  isDivider: boolean = false;
  /** ForEach 键：内容/状态变化即变键，强制重建对应气泡（编辑/状态机的可见刷新） */
  key: string = '';
  headerText: string = '';
  bubble: MessageBubbleModel | null = null;
}

@Component
export struct ChatPanel {
  @Prop @Watch('onChatIdChanged') chatId: number = 0;
  /** 论坛话题 id（0 = 普通）；变化随 chatId 的 @Watch 一起触发重激活 */
  @Prop @Watch('onChatIdChanged') threadId: number = 0;
  @State entries: Array<ChatEntryModel> = [];
  @State inputText: string = '';
  @State loadingOlder: boolean = false;
  @State allLoaded: boolean = false;
  @State firstPageReady: boolean = false;
  /** 首屏/重拉请求在途（M5 空态语义：此时显示「加载中…」而非「暂无消息」） */
  @State firstPagePending: boolean = false;
  // 全屏媒体覆盖层（图片预览 / 视频播放；bindContentCover 挂根布局）
  @State overlayKind: string = OverlayKind.NONE;
  // 查看器清单（M7-B1）：会话当前窗口内全部照片 + 定位下标
  @State viewerPhotos: Array<ViewerPhoto> = [];
  @State viewerStartIndex: number = 0;
  @State overlayVideoPath: string = '';
  @State overlayVideoTitle: string = '';
  // 回复模式（M6-2）：replyToMessageId > 0 时输入区上方挂引用预览条，发送携带 reply_to
  @State replyToMessageId: number = 0;
  @State replyPreviewLabel: string = '';
  // 编辑模式（M6-3）：editMessageId > 0 时输入区为「编辑消息」态（发送改调 editMessage*）
  @State editMessageId: number = 0;
  @State editPreviewLabel: string = '';
  /** 编辑目标是否媒体 caption（true=editMessageCaption / false=editMessageText） */
  private editIsCaption: boolean = false;
  /** 编辑 caption 时原消息 show_caption_above_media 透传（schema 必填） */
  private editShowAbove: boolean = false;
  /** 进入编辑前的输入框草稿（取消编辑时还原，避免原文残留成新草稿） */
  private preEditDraft: string = '';
  /** 转发源（M6-3/M7-D3）：待转发消息 id 列表（ForwardPicker 选定目标后消费） */
  private forwardMessageIds: Array<number> = [];
  // 会话内搜索（M6-5）：@Link 由聊天区顶栏 🔍 开关（Index lg / ChatPage sm 双入口）
  @Link showSearch: boolean;
  @State searchQuery: string = '';
  @State searchHits: Array<SearchHit> = [];
  @State searchPending: boolean = false;
  @State searchDone: boolean = false;
  /** 搜索请求序号（PR17 审计 P1：慢响应丢弃，防跨会话/跨查询旧结果覆盖） */
  private searchSeq: number = 0;
  /** 搜索结果导航游标（M7-P：↑/↓ 钮在命中间跳转） */
  @State searchHitCursor: number = 0;
  // 输入面板（M7-A1）：'' = 关闭；emoji/贴纸/GIF（A2/A3 扩展）
  @Link panelKind: string;
  // 置顶条跳转请求（M7-D2）：宿主写入目标消息 id，@Watch 触发跳转后归零
  @Prop @Watch('onJumpRequestChanged') jumpRequest: number = 0;
  /** 当前会话置顶消息 id（0 无；气泡菜单判定，M7-D2；@Prop 随宿主刷新） */
  @Prop chatPinnedId: number = 0;
  // 底部弹层（同一组件只能挂一个 bindSheet，举报/翻译共用 + sheetMode 切换）
  @State sheetVisible: boolean = false;
  @State sheetMode: string = '';
  // F14 定时选择面板状态：目标 scheduled 消息 id（0=新建定时），内嵌选择器当前值
  @State pickTargetId: number = 0;
  @State pickDate: Date = new Date();
  @State pickTime: Date = new Date();
  /** F14：入口条可见性（观察者镜像 store flag——直接读 store 属非观察态） */
  @State schedBarVisible: boolean = false;
  /** F14：scheduled 列表镜像（面板渲染用） */
  @State scheduledItems: Array<Record<string, Object>> = [];
  // 举报（reportChat 三态流）：OptionRequired 出原因列表弹层；TextRequired 需说明
  @State reportTitle: string = '';
  @State reportOptions: Array<ReportOptionItem> = [];
  private reportMessageId: number = 0;
  /** 会话不可举报（TDLib "Chat can't be reported" 后置位，隐藏菜单项） */
  @State reportBlocked: boolean = false;
  private reportPendingOptionId: string = '';
  /** F31：举报说明输入（TextRequired 且必填时弹层里的文本） */
  @State reportTextInput: string = '';
  @State reportTextPending: boolean = false;
  // 发送联系人（F06）：姓名 + 号码 → sendMessage(inputMessageContact)
  @State contactFirstName: string = '';
  @State contactLastName: string = '';
  @State contactPhone: string = '';
  @State contactSending: boolean = false;
  // 创建投票（F05）：问题 + 选项 + 匿名/多选开关；提交走 sendMessage(inputMessagePoll)
  @State pollQuestion: string = '';
  @State pollOptionInputs: Array<string> = ['', ''];
  @State pollAnonymous: boolean = true;
  @State pollMultiple: boolean = false;
  @State pollSending: boolean = false;
  // 翻译（translateText）：结果底部弹层（原消息仍在屏上，面板只放译文）
  @State translateResult: string = '';
  /** F30：目标语言（BCP-47 语言码；切换即重译） */
  @State translateTargetLang: string = '';
  /** F30：待译原文（切目标语言时复用，不必回查消息） */
  private translateSourceText: string = '';
  /** F30 选区翻译：原文预览（非空=本次面板来自选区翻译；面板内展示供用户确认） */
  @State translateSourcePreview: string = '';
  /** F30：翻译失败原因（面板内展示 + 可重试；不再直接关面板丢上下文） */
  @State translateError: string = '';
  @State translateSourceLabel: string = '';
  @State translatePending: boolean = false;
  // 多选批量（M7-D3）：selectionMode 下气泡点击切换选中；底栏批量转发/删除
  @State selectionMode: boolean = false;
  @State selectedIds: Array<number> = [];
  // 导航件（M7-E）：未读分隔线是否展示 + 浮动回底钮可见性
  @State showUnreadDivider: boolean = false;
  @State showScrollDown: boolean = false;
  // 语音录制（M7-F2）：recording 态替换输入区（计时 + 取消/发送）
  @State recordingState: string = 'idle';
  @State recordingSec: number = 0;
  private voiceRecorder: VoiceNoteRecorder = new VoiceNoteRecorder();
  // @mention 补全（M7-A3）：命中成员并行数组（userId/name/username）
  @State mentionUserIds: Array<number> = [];
  @State mentionNames: Array<string> = [];
  @State mentionUsernames: Array<string> = [];
  private mentionTimer: number = -1;
  private mentionSeq: number = 0;
  // 跳转高亮（M6-2）：目标消息 id + 到期时间戳（setTimeout 清除）
  @State highlightMessageId: number = 0;
  private highlightTimer: number = -1;
  /** 待跳转消息（目标不在已加载窗口时先 loadAround 再定位；rebuild 内消费） */
  private pendingJumpId: number = 0;
  private actionSeq: number = 0;
  private scroller: Scroller = new Scroller();
  /** 已 activate 的会话 id（@Watch 换会话时先 deactivate，@Watch 回调不提供旧值故自记） */
  private activatedChatId: number = 0;
  /**
   * 受控 TextArea 回声守卫（PR13 审计 P1-2）：程序化改写 inputText（发送清空/切会话恢复）后，
   * IME 组合态可能携旧值再触发一次 onChange 回填。改写前把「即将被替换的旧文本」记入守卫字段，
   * onChange 命中同值即判回声丢弃（一次性，命中即清）。新输入产生不同值不受影响。
   */
  private inputEchoGuard: string = '';
  /**
   * 输入框是否被用户/发送流程改动过（F22 草稿守卫）。
   * 只有「真的动过输入」才在切会话/销毁时写草稿——否则启动恢复时序里一次空文本回写
   * 会把刚加载的草稿抹成空（实测：重启后 drafts.json 立刻变 '{}'）。
   */
  private inputDirty: boolean = false;

  private applyProgrammaticInput(text: string): void {
    this.inputEchoGuard = this.inputText;
    this.inputText = text;
  }
  /** 首屏定位标记：首次数据到达前不做锚定/跟底 */
  private positioned: boolean = false;
  private readonly storeObserver: MessageStoreObserver = (chatId: number): void => {
    if (chatId === this.chatId) {
      // F14：scheduled 状态/列表镜像进 @State（§十二坑1——store getter 在 if/build 里
      // 属非观察态，部分更新下永不重算；条可见性与面板列表由此驱动）
      this.schedBarVisible = MessageStore.getInstance().hasScheduledFlagOf(chatId);
      this.scheduledItems = MessageStore.getInstance().getScheduled(chatId);
      this.rebuild();
    }
  };
  // 会话对象变化（M7-E：已读游标推进使未读分隔条消退；置顶/未读数联动刷新）
  private readonly chatObserver: ChatListObserver = (): void => {
    this.rebuild();
  };
  // 用户对象/昵称到达（UI 打磨）：群聊发送者昵称异步补齐后重建刷新
  private readonly userObserver: () => void = (): void => {
    this.rebuild();
  };

  aboutToAppear(): void {
    this.voiceRecorder.setStateListener((state: string, durationSec: number): void => {
      this.recordingState = state;
      this.recordingSec = durationSec;
    });
    MessageStore.getInstance().addObserver(this.storeObserver);
    ChatListStore.getInstance().addObserver(this.chatObserver);
    UserStore.getInstance().addObserver(this.userObserver);
    this.switchChat();
  }

  aboutToDisappear(): void {
    this.voiceRecorder.abortIfRecording(); // 销毁兜底：录音中强停丢弃
    MessageStore.getInstance().removeObserver(this.storeObserver);
    ChatListStore.getInstance().removeObserver(this.chatObserver);
    UserStore.getInstance().removeObserver(this.userObserver);
    if (this.mentionTimer >= 0) {
      clearTimeout(this.mentionTimer); // 销毁清防抖（PR26 审计 P2-2：孤儿请求）
      this.mentionTimer = -1;
    }
    if (this.activatedChatId !== 0) {
      // 组件销毁（sm 返回）前保存当前输入为本地草稿（M6-1）。
      // PR13 审计 P1-1：登出流程 reset 先行、组件后拆卸——此时登录态已离开 ready，
      // 残留 inputText 若回写会把跨账号内容塞进已清空的草稿仓，故按登录态守卫跳过
      if (AuthService.getInstance().getAuthState() === AppAuthState.READY &&
        (this.inputDirty || this.inputText.trim().length > 0)) {
        DraftStore.getInstance().save(this.activatedChatId, this.inputText);
      }
      this.inputDirty = false;
      MessageStore.getInstance().deactivateChat(this.activatedChatId);
      // 通知触发规则接线：组件销毁后该会话不再视为「用户正在看」（新消息恢复通知）。
      // 直接清 0（而非尝试恢复某个「上一会话」）的前提：Index 通知路由已做 sm 栈归一化
      // （栈内至多一个 ChatPage 且 Index 常驻栈底），本组件销毁时栈下必无被覆盖的其他
      // 会话面板——「返回底层 ChatPage 需恢复 activeChat」的场景已不存在（复审 LOW-10
      // 随 MEDIUM-3 栈归一化闭合）。
      NotificationService.getInstance().setActiveChat(0);
      this.activatedChatId = 0;
    }
  }

  /** @Prop chatId 变化（Index 切换选中会话）：换会话不重建组件 */
  onChatIdChanged(propName: string): void {
    this.switchChat();
  }

  /** 置顶条点击跳转（M7-D2）：目标消息定位后经回调归零（@Prop 单向，宿主防同值不触发） */
  onJumpRequestChanged(): void {
    if (this.jumpRequest > 0) {
      const target: number = this.jumpRequest;
      this.onJumpConsumed();
      this.jumpToMessage(target);
    }
  }

  private switchChat(): void {
    if (this.chatId === this.activatedChatId) {
      return;
    }
    if (this.activatedChatId !== 0) {
      // 切走前保存旧会话输入为本地草稿（M6-1；空文本等价清除）。
      // 守卫：未改动过的输入不写，避免程序化清空把已恢复的草稿抹掉（F22）
      if (this.inputDirty || this.inputText.trim().length > 0) {
        DraftStore.getInstance().save(this.activatedChatId, this.inputText);
      }
      this.inputDirty = false;
      MessageStore.getInstance().deactivateChat(this.activatedChatId);
    }
    this.activatedChatId = this.chatId;
    // 通知触发规则接线（md/lg 选中变化 / sm ChatPage 推入弹出同一入口）：
    // 更新「正被查看的会话」，切到即撤该会话未读通知（已读）
    NotificationService.getInstance().setActiveChat(this.chatId);
    this.positioned = false;
    this.entries = [];
    // 回复/编辑/跳转状态归零（PR14 审计 P1-1 同源）：均属旧会话，残留会导致
    // reply_to/editMessage 指向异会话消息（服务端必拒）与幽灵高亮
    this.replyToMessageId = 0;
    this.replyPreviewLabel = '';
    this.editMessageId = 0;
    this.editPreviewLabel = '';
    this.editIsCaption = false;
    this.editShowAbove = false;
    this.preEditDraft = '';
    this.forwardMessageIds = [];
    this.overlayKind = OverlayKind.NONE;
    this.panelKind = PanelKind.NONE;
    this.pendingJumpId = 0;
    this.clearMentions();
    this.exitSelection();
    this.showScrollDown = false; // PR33 审计 P2：切会话浮钮归零
    this.searchHitCursor = 0; // PR37 审计 P2：搜索导航游标随会话归零
    if (this.recordingState === VoiceRecorderState.RECORDING ||
      this.recordingState === VoiceRecorderState.PROCESSING) {
      this.voiceRecorder.abortIfRecording(); // 切会话强停丢弃（M7-F2）
    }
    // 搜索态归零（M6-5）：结果与输入属旧会话
    this.searchQuery = '';
    this.searchHits = [];
    this.searchPending = false;
    if (this.highlightMessageId !== 0) {
      this.highlightMessageId = 0;
      if (this.highlightTimer >= 0) {
        clearTimeout(this.highlightTimer);
        this.highlightTimer = -1;
      }
    }
    // 恢复新会话本地草稿（M6-1；无草稿为空串）。守卫旧文本防 IME 回声（PR13 审计 P1-2）
    this.applyProgrammaticInput(DraftStore.getInstance().restore(this.chatId));
    if (this.chatId !== 0) {
      MessageStore.getInstance().activateChat(this.chatId, this.threadId);
      this.rebuild();
    }
  }

  build() {
    // 根容器用 Column + .overlay()：bindContentCover 在本组件链上不生效（F08 实测弹不出），
    // 覆盖层改由 overlay 承载；同时避免 Stack 造成的高度测量不确定（见文件末尾注释）
    Column() {
      // 会话内搜索条（M6-5）：顶栏 🔍 开关；Enter/按钮触发；结果面板随展示
      if (this.showSearch) {
        this.searchBar()
      }
      if (this.loadingOlder) {
        Text('加载更早消息…')
          .fontSize(11)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .height(22)
          .margin({ top: 4 })
      }
      // F14 定时消息入口条：会话存在 scheduled 消息时显示（updateChatHasScheduledMessages
      // / scheduled 更新驱动 notifyChanged → build 重读 flag；静态求值安全性由整页重挂载兜底）
      if (this.chatId !== 0 && this.schedBarVisible) {
        Column() {
          this.scheduledEntryBar()
        }
        .onClick((): void => {
          this.openScheduledSheet();
        })
      }
      if (this.entries.length === 0) {
        this.emptyState()
      } else {
          Stack({ alignContent: Alignment.BottomEnd }) {
            List({ space: 0, scroller: this.scroller }) {
          ForEach(this.entries, (entry: ChatEntryModel) => {
            ListItem() {
              if (entry.isHeader) {
                this.dayHeader(entry)
              } else if (entry.isDivider) {
                this.unreadDivider()
              } else if (entry.bubble !== null) {
                MessageBubble({
                  model: entry.bubble,
                  chatPinnedId: this.chatPinnedId,
                  chatReportBlocked: this.reportBlocked,
                  selectionMode: entry.bubble !== null ? entry.bubble.selectionMode : false,
                  selected: entry.bubble !== null ? entry.bubble.selected : false,
                  onEnterSelection: (messageId: number): void => {
                    this.enterSelection(messageId);
                  },
                  onToggleSelect: (messageId: number): void => {
                    this.toggleSelect(messageId);
                  },
                  onRetry: (messageId: number): void => {
                    this.retryMessage(messageId);
                  },
                  onBotButton: (messageId: number, button: BotButton): void => {
                    this.handleBotButton(messageId, button);
                  },
                  onPhotoOpen: (messageId: number): void => {
                    this.openPhotoPreview(messageId);
                  },
                  onVideoOpen: (localPath: string, title: string): void => {
                    this.openVideoPlayer(localPath, title);
                  },
                  onReplyAction: (messageId: number): void => {
                    this.startReply(messageId);
                  },
                  onDeleteAction: (messageId: number): void => {
                    this.confirmDeleteMessage(messageId);
                  },
                  onReplyJump: (messageId: number): void => {
                    this.jumpToMessage(messageId);
                  },
                  onEditAction: (messageId: number): void => {
                    this.startEdit(messageId);
                  },
                  onForwardAction: (messageId: number): void => {
                    this.openForwardPicker([messageId]);
                  },
                  onReactionPicker: (messageId: number): void => {
                    this.openReactionPicker(messageId);
                  },
                  onPinToggle: (messageId: number, pinned: boolean): void => {
                    MessageStore.getInstance().setPinned(this.chatId, messageId, pinned);
                    this.onPinAction();
                  },
                  onReactionAdd: (messageId: number, emoji: string): void => {
                    MessageStore.getInstance().setReaction(this.chatId, messageId, emoji);
                  },
                  onReactionRemove: (messageId: number, emoji: string): void => {
                    MessageStore.getInstance().removeReaction(this.chatId, messageId, emoji);
                  },
                  onReportAction: (messageId: number): void => {
                    this.startReport(messageId);
                  },
                  onReadInfoAction: (messageId: number): void => {
                    this.requestReadInfo(messageId);
                  },
                  onTranslateAction: (messageId: number): void => {
                    this.translateMessage(messageId);
                  },
                  onTranslateSelection: (text: string): void => {
                    this.translateSelection(text);
                  },
                  onPollVote: (messageId: number, poll: PollModel, optionIds: Array<number>): void => {
                    this.votePoll(messageId, poll, optionIds);
                  }
                })
              }
            }
          }, (entry: ChatEntryModel) => entry.key)
        }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.None)
            .cachedCount(8)
        // 官方聊天流方案（API 19+）：初始布局对齐末项、内容不足一屏底部对齐、
        // 插入条目时上方内容上移——头部插入锚定/新消息跟底由其接管（M3 复审修复）
        .stackFromEnd(true)
        .onReachStart((): void => {
          this.loadOlder();
        })
        .onScrollIndex((first: number, last: number): void => {
          // 浮动回底钮（M7-E）：非底部时可见
          this.showScrollDown = last < this.entries.length - 1;
        })
          if (this.showScrollDown) {
            this.scrollDownButton()
          }
          }
          .width('100%')
          .layoutWeight(1)
      }
      // @mention 补全浮层（M7-A3）：输入区上方，≤6 条
      if (this.mentionUserIds.length > 0) {
        Column() {
          ForEach(this.mentionUserIds, (userId: number, index: number) => {
            Row({ space: 8 }) {
              Circle({ width: 28, height: 28 })
                .fill(ChatUi.avatarColor(userId))
              Text(this.mentionNames[index])
                .fontSize(14)
                .fontColor(ChatUi.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(`@${this.mentionUsernames[index]}`)
                .fontSize(12)
                .fontColor(ChatUi.ACCENT)
            }
            .width('100%')
            .height(40)
            .padding({ left: 12, right: 12 })
            .alignItems(VerticalAlign.Center)
            .onClick((): void => {
              this.insertMention(index);
            })
          }, (userId: number, index: number) => `${userId}_${index}_${this.mentionUsernames[index]}`)
        }
        .width('100%')
        .constraintSize({ maxHeight: 180 })
        .backgroundColor(ChatUi.LIST_BG)
        .border({ width: { top: 0.5 }, color: ChatUi.SEARCH_BG })
      }
      if (this.panelKind !== PanelKind.NONE) {
        InputPanel({
          onEmojiPick: (emoji: string): void => {
            this.applyProgrammaticInput(this.inputText + emoji);
          },
          onStickerPick: (sticker: Record<string, Object>): void => {
            MessageStore.getInstance().sendSticker(this.chatId, sticker);
          },
          onGifPick: (sticker: Record<string, Object>): void => {
            MessageStore.getInstance().sendAnimation(this.chatId, sticker);
          },
          onClose: (): void => {
            this.closePanel();
          }
        })
      }
      if (this.recordingState === VoiceRecorderState.RECORDING ||
        this.recordingState === VoiceRecorderState.PROCESSING) {
        // 录制条（M7-F2）：红点 + 计时 + 取消 / 发送
        Row({ space: 12 }) {
          Circle({ width: 10, height: 10 })
            .fill(ChatUi.BUBBLE_ERROR)
          Text(this.formatRecordingTime(this.recordingSec))
            .fontSize(15)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .layoutWeight(1)
          Text('取消')
            .fontSize(14)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .borderRadius(16)
            .backgroundColor(ChatUi.SEARCH_BG)
            .onClick((): void => {
              this.cancelRecording();
            })
          Text(this.recordingState === VoiceRecorderState.PROCESSING ? '处理中…' : '发送')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .borderRadius(16)
            .backgroundColor(ChatUi.ACCENT)
            .opacity(this.recordingState === VoiceRecorderState.RECORDING ? 1 : 0.5)
            .onClick((): void => {
              this.stopRecordingAndSend();
            })
        }
        .width('100%')
        .constraintSize({ minHeight: 60 })
        .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(ChatUi.LIST_BG)
      } else if (this.selectionMode) {
        // 批量操作条（M7-D3）：转发(N) / 删除(N) / 取消——替换输入区
        Row({ space: 12 }) {
          Text(`已选 ${this.selectedIds.length}`)
            .fontSize(13)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .layoutWeight(1)
          Text('取消')
            .fontSize(14)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .borderRadius(16)
            .backgroundColor(ChatUi.SEARCH_BG)
            .onClick((): void => {
              this.exitSelection();
            })
          Text('删除')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(ChatUi.BUBBLE_ERROR)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .borderRadius(16)
            .backgroundColor(ChatUi.SEARCH_BG)
            .opacity(this.selectedIds.length > 0 ? 1 : 0.4)
            .onClick((): void => {
              this.confirmDeleteSelected();
            })
          Text('转发')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .borderRadius(16)
            .backgroundColor(ChatUi.ACCENT)
            .opacity(this.selectedIds.length > 0 ? 1 : 0.4)
            .onClick((): void => {
              this.forwardSelected();
            })
        }
        .width('100%')
        .constraintSize({ minHeight: 60 })
        .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(ChatUi.LIST_BG)
      } else {
        this.inputBar()
      }
      // 全屏媒体覆盖层（图片预览 / 视频播放）：position 绝对定位不参与布局；
      // 仅在激活时渲染——.overlay() 会常驻一个满尺寸空层吞掉全部指针事件（滚轮/点击/右键
      // 全部失效，2026-12-21 实测：空 overlay Stack 盖住消息列表与输入框）
      if (this.overlayKind !== OverlayKind.NONE) {
        Column() {
          this.mediaOverlayBuilder()
        }
        .width('100%')
        .height('100%')
        .backgroundColor(ChatUi.CHAT_BG)
        .position({ x: 0, y: 0 })
      }
    }
    .width('100%')
    .layoutWeight(1)
    // F20 日间墙纸：自设渐变近似官方日间墙纸（深色回退单色）；静态求值安全——切主题走整页重挂载
    .linearGradient({
      direction: GradientDirection.RightBottom,
      colors: ChatUi.wallpaperColors(),
      repeating: false
    })
    // 底部弹层（举报原因 / 译文共用；ArkUI 单组件只允许一个 bindSheet）
    .bindSheet($$this.sheetVisible, this.sheetContent(), {
      preferType: SheetType.CENTER,
      height: this.sheetMode === SCHEDULED_SHEET_MODE || this.sheetMode === SCHEDULED_PICK_SHEET_MODE
        ? SheetSize.LARGE : SheetSize.MEDIUM,
      dragBar: true,
      // F30：译文面板用自绘关闭钮（系统 X 在应用内深色主题下不可辨，且与首行内容重叠），
      // 其余弹层维持系统关闭钮
      showClose: this.sheetMode !== TRANSLATE_SHEET_MODE,
      backgroundColor: ChatUi.LIST_BG,
      onDisappear: (): void => {
        this.sheetVisible = false;
        this.sheetMode = '';
      }
    })
  }

  // ---------------- 定时消息（F14） ----------------

  /** 定时消息入口条：会话存在 scheduled 消息时显示，点击开面板（顺带懒刷新列表） */
  @Builder
  scheduledEntryBar() {
    Row({ space: 8 }) {
      SymbolIcon({ symbol: $r('sys.symbol.clock'), iconSize: 15, iconColor: ChatUi.ACCENT })
      Text('定时消息')
        .fontSize(13)
        .fontColor(ChatUi.ACCENT)
      Blank()
      Text('›')
        .fontSize(14)
        .fontColor(ChatUi.TEXT_SECONDARY)
    }
    .width('100%')
    .height(38)
    .padding({ left: 16, right: 16 })
    .backgroundColor(ChatUi.INPUT_BG)
  }

  /** 打开 scheduled 面板（onClick 挂 build 外层节点——§十二坑2） */
  private openScheduledSheet(): void {
    this.sheetMode = SCHEDULED_SHEET_MODE;
    this.sheetVisible = true;
    MessageStore.getInstance().loadScheduled(this.chatId);
  }

  /** 发送钮菜单（长按/右键）：定时发送（官方 Schedule Message 简化） */
  @Builder
  sendButtonMenu() {
    Menu() {
      MenuItem({
        content: '定时发送…',
        symbolStartIcon: menuIconModifier($r('sys.symbol.clock'), ChatUi.TEXT_PRIMARY)
      })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.onScheduleRequest();
        })
    }
  }

  /** 定时发送入口：打开内嵌选择面板（dialog 注入不可穿透，见 F14 §5） */
  private onScheduleRequest(): void {
    if (this.inputText.trim().length === 0) {
      this.showToast('先输入消息内容');
      return;
    }
    this.pickTargetId = 0;
    this.pickDate = new Date();
    this.pickTime = new Date();
    this.sheetMode = SCHEDULED_PICK_SHEET_MODE;
    this.sheetVisible = true;
  }

  /** 改时间入口（面板内单条操作）：预填原 send_date；验收钩子另移 +1h 模拟轮盘改动 */
  private onReschedulePick(item: Record<string, Object>): void {
    this.pickTargetId = TdJson.readNumber(item, TdField.ID);
    const d: Date = new Date(MessageStore.getInstance().scheduledSendDateOf(item) * 1000);
    this.pickDate = d;
    this.pickTime = d;
    this.sheetMode = SCHEDULED_PICK_SHEET_MODE;
    this.sheetVisible = true;
  }

  /** 选择面板确认：新建定时 / 修改定时共路；过去时间拒绝 */
  private confirmPick(): void {
    const sendDate: number = Math.floor(new Date(
      this.pickDate.getFullYear(), this.pickDate.getMonth(), this.pickDate.getDate(),
      this.pickTime.getHours(), this.pickTime.getMinutes(), 0).getTime() / 1000);
    if (sendDate <= Math.floor(Date.now() / 1000)) {
      this.showToast('定时时间需晚于当前时间');
      return;
    }
    if (this.pickTargetId > 0) {
      MessageStore.getInstance().changeScheduledTime(this.chatId, this.pickTargetId, sendDate)
        .then((): void => {
          this.sheetVisible = false;
          this.sheetMode = '';
          this.showToast('已修改定时');
        })
        .catch((e: Error): void => {
          this.showToast(e.message.length > 0 ? e.message : '修改定时失败');
        });
    } else {
      const text: string = this.inputText;
      MessageStore.getInstance().scheduleText(this.chatId, text, sendDate)
        .then((): void => {
          this.applyProgrammaticInput('');
          DraftStore.getInstance().clear(this.chatId);
          this.sheetVisible = false;
          this.sheetMode = '';
          this.showToast('消息已定时');
        })
        .catch((e: Error): void => {
          this.showToast(e.message.length > 0 ? e.message : '定时发送失败');
        });
    }
  }

  /** scheduled 单条展示时间（send_date →「M月D日 HH:mm」） */
  private scheduleTimeLabel(item: Record<string, Object>): string {
    const d: Date = new Date(MessageStore.getInstance().scheduledSendDateOf(item) * 1000);
    const hh: string = String(d.getHours()).padStart(2, '0');
    const mm: string = String(d.getMinutes()).padStart(2, '0');
    return `${d.getMonth() + 1}月${d.getDate()}日 ${hh}:${mm}`;
  }

  /** F14：定时消息面板（列表简化渲染 + 立即发送/改时间/删除） */
  @Builder
  scheduledSheet() {
    Column() {
      Row() {
        Text('定时消息')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
        Blank()
        Text('关闭')
          .fontSize(14)
          .fontColor(ChatUi.ACCENT)
          .onClick((): void => {
            this.sheetVisible = false;
            this.sheetMode = '';
          })
      }
      .width('100%')
      .height(48)
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)

      if (this.scheduledItems.length === 0) {
        Column() {
          Text('暂无定时消息')
            .fontSize(13)
            .fontColor(ChatUi.TEXT_SECONDARY)
        }
        .width('100%')
        .height(120)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(MessageStore.getInstance().getScheduled(this.chatId),
            (item: Record<string, Object>): void => {
              this.scheduledItemRow(item)
            },
            (item: Record<string, Object>): string =>
              `${TdJson.readNumber(item, TdField.ID)}_${MessageStore.getInstance().scheduledSendDateOf(item)}`)
        }
        .layoutWeight(1)
        .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }

  @Builder
  scheduledItemRow(item: Record<string, Object>) {
    Row({ space: 8 }) {
      Column({ space: 3 }) {
        Text(this.scheduleTimeLabel(item))
          .fontSize(12)
          .fontColor(ChatUi.ACCENT)
        Text(MessageContent.previewTextOf(item))
          .fontSize(14)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('发送')
        .fontSize(13)
        .fontColor(ChatUi.ACCENT)
        .onClick((): void => {
          MessageStore.getInstance().sendScheduledNow(this.chatId, TdJson.readNumber(item, TdField.ID))
            .then((): void => {
              this.showToast('已立即发送');
            })
            .catch((e: Error): void => {
              this.showToast(e.message.length > 0 ? e.message : '立即发送失败');
            });
        })
      Text('改时间')
        .fontSize(13)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.onReschedulePick(item);
        })
      Text('删除')
        .fontSize(13)
        .fontColor(ChatUi.BUBBLE_ERROR)
        .onClick((): void => {
          MessageStore.getInstance().deleteScheduled(this.chatId, TdJson.readNumber(item, TdField.ID))
            .then((): void => {
              this.showToast('已删除');
            })
            .catch((e: Error): void => {
              this.showToast(e.message.length > 0 ? e.message : '删除失败');
            });
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  /** F14：定时选择面板（内嵌 DatePicker/TimePicker；新建与改时间共路） */
  @Builder
  schedulePickSheet() {
    Column({ space: 12 }) {
      Row() {
        Text(this.pickTargetId > 0 ? '修改定时' : '定时发送')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
        Blank()
        Text('关闭')
          .fontSize(14)
          .fontColor(ChatUi.ACCENT)
          .onClick((): void => {
            this.sheetVisible = false;
            this.sheetMode = '';
          })
      }
      .width('100%')
      .height(48)
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)

      Column({ space: 8 }) {
        DatePicker({ start: new Date(2020, 0, 1), end: new Date(2100, 11, 31), selected: this.pickDate })
          .lunar(false)
          .width(300)
          .height(110)
          .onChange((value: DatePickerResult): void => {
            this.pickDate = new Date(
              value.year ?? this.pickDate.getFullYear(),
              value.month ?? this.pickDate.getMonth(),
              value.day ?? this.pickDate.getDate());
          })
        TimePicker({ selected: this.pickTime })
          .width(220)
          .height(110)
          .onChange((value: TimePickerResult): void => {
            const d: Date = this.pickTime;
            this.pickTime = new Date(d.getFullYear(), d.getMonth(), d.getDate(),
              value.hour ?? d.getHours(), value.minute ?? d.getMinutes());
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      Row() {
        Text(this.pickTargetId > 0 ? '确认修改' : '确认定时')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .height(40)
          .padding({ left: 32, right: 32 })
          .borderRadius(8)
          .backgroundColor('#265288C1')
          .onClick((): void => {
            this.confirmPick();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }

  /** 弹层分发（mode 决定内容） */
  @Builder
  sheetContent() {
    if (this.sheetMode === REPORT_SHEET_MODE) {
      this.reportSheet()
    } else if (this.sheetMode === REPORT_TEXT_SHEET_MODE) {
      this.reportTextSheet()
    } else if (this.sheetMode === TRANSLATE_SHEET_MODE) {
      this.translateSheet()
    } else if (this.sheetMode === POLL_SHEET_MODE) {
      this.createPollSheet()
    } else if (this.sheetMode === CONTACT_SHEET_MODE) {
      this.sendContactSheet()
    } else if (this.sheetMode === SCHEDULED_SHEET_MODE) {
      this.scheduledSheet()
    } else if (this.sheetMode === SCHEDULED_PICK_SHEET_MODE) {
      this.schedulePickSheet()
    }
  }

  /** 译文面板：标题（来源 → 目标语言）+ 可滚动译文 */
  @Builder
  translateSheet() {
    Column() {
      // 标题行 + 自绘关闭钮（showClose 关掉系统 X：深色主题不可辨且与内容重叠）
      Row() {
        Text(this.translateSourceLabel.length > 0 ? this.translateSourceLabel : '翻译')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .layoutWeight(1)
        SymbolIcon({ symbol: $r('sys.symbol.xmark'), iconSize: 16, iconColor: ChatUi.TEXT_SECONDARY })
          .padding(8)
          .onClick((): void => {
            this.sheetVisible = false;
          })
      }
      .width('100%')
      .padding({ left: 16, right: 8, top: 4 })
      .margin({ bottom: 4 })
      // F30 选区翻译：原文预览（仅选区路径有值）——让用户一眼确认翻的是选区而非整条
      if (this.translateSourcePreview.length > 0) {
        Text(this.translateSourcePreview)
          .fontSize(13)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ left: 20, right: 20, top: 2, bottom: 4 })
      }
      // F30：目标语言切换（点选即重译；当前语言高亮）
      Scroll() {
        Row({ space: 8 }) {
          ForEach(TRANSLATE_LANGS, (pair: Array<string>) => {
            Text(pair[1])
              .fontSize(13)
              .fontColor(pair[0] === this.translateTargetLang ? '#FFFFFF' : ChatUi.TEXT_PRIMARY)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .borderRadius(14)
              .backgroundColor(pair[0] === this.translateTargetLang ? ChatUi.ACCENT : ChatUi.SEARCH_BG)
              .onClick((): void => {
                if (pair[0] === this.translateTargetLang) {
                  return;
                }
                this.requestTranslation(pair[0]);
              })
          }, (pair: Array<string>) => pair[0])
        }
        .padding({ left: 16, right: 16 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .margin({ bottom: 6 })
      if (this.translatePending) {
        LoadingProgress()
          .width(36)
          .height(36)
          .color(ChatUi.ACCENT)
          .margin({ top: 24 })
      } else if (this.translateError.length > 0) {
        Column({ space: 10 }) {
          Text(this.translateError)
            .fontSize(14)
            .fontColor(ChatUi.BUBBLE_ERROR)
          Text('重试')
            .fontSize(14)
            .fontColor(ChatUi.ACCENT)
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .borderRadius(16)
            .backgroundColor(ChatUi.SEARCH_BG)
            .onClick((): void => {
              this.requestTranslation(this.translateTargetLang);
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        Scroll() {
          Text(this.translateResult)
            .fontSize(15)
            .lineHeight(21)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .width('100%')
            .padding({ left: 20, right: 20, bottom: 20 })
            .copyOption(CopyOptions.LocalDevice)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
      Row() {
        Blank()
        Text('复制译文')
          .fontSize(14)
          .fontColor(ChatUi.ACCENT)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .onClick((): void => {
            if (this.translateResult.length === 0) {
              return;
            }
            const data: pasteboard.PasteData =
              pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.translateResult);
            pasteboard.getSystemPasteboard().setData(data).catch((): void => {
            });
            this.showToast('已复制译文');
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 16 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }

  /** F30：按指定目标语言重译当前原文（切语言 / 首次翻译共用） */
  private requestTranslation(lang: string): void {
    if (this.translateSourceText.length === 0) {
      return;
    }
    this.translateTargetLang = lang;
    this.translateSourceLabel = `翻译为 ${this.translateLangLabel(lang)}`;
    this.translateResult = '';
    this.translateError = '';
    this.translatePending = true;
    MessageStore.getInstance().translateText(this.translateSourceText, lang)
      .then((result: Record<string, Object>): void => {
        const textObj: Object | undefined = result['text'];
        this.translateResult = typeof textObj === 'string' ? textObj as string : '';
        this.translatePending = false;
        if (this.translateResult.length === 0) {
          this.translateError = '翻译失败';
        }
      })
      .catch((reason: string): void => {
        this.translatePending = false;
        this.translateError = reason.length > 0 ? reason : '翻译失败';
      });
  }

  /** F30：语言码 → 显示名（未在预设里时用大写语言码） */
  private translateLangLabel(code: string): string {
    for (const pair of TRANSLATE_LANGS) {
      if (pair[0] === code) {
        return pair[1];
      }
    }
    return code.toUpperCase();
  }

  /** 举报原因列表弹层（标题 + 原因项；点选 → reportChat 二次调用） */
  @Builder
  reportSheet() {
    Column() {
      Text(this.reportTitle.length > 0 ? this.reportTitle : '请选择举报原因')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .margin({ top: 12, bottom: 6 })
      List() {
        ForEach(this.reportOptions, (opt: ReportOptionItem) => {
          ListItem() {
            Text(opt.text)
              .fontSize(15)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .width('100%')
              .height(48)
              .padding({ left: 20, right: 20 })
          }
          .onClick((): void => {
            this.pickReportOption(opt);
          })
        }, (opt: ReportOptionItem, index: number) => `${opt.id}_${index}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }

  /**
   * 举报说明弹层（F31）：reportChatResultTextRequired 且 is_optional=false 时使用。
   * 提交后带 option_id + text 再调一次 reportChat；空文本禁用提交。
   */
  @Builder
  reportTextSheet() {
    Column() {
      Text(this.reportTitle.length > 0 ? this.reportTitle : '请填写举报说明')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .margin({ top: 12, bottom: 10 })
      TextArea({ text: this.reportTextInput, placeholder: '请说明举报原因（必填）' })
        .width('90%')
        .height(120)
        .fontSize(14)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .placeholderColor(ChatUi.TEXT_SECONDARY)
        .backgroundColor(ChatUi.SEARCH_BG)
        .borderRadius(10)
        .padding(10)
        .onChange((value: string): void => {
          this.reportTextInput = value;
        })
      Row({ space: 10 }) {
        Text('取消')
          .fontSize(15)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .height(38)
          .padding({ left: 18, right: 18 })
          .borderRadius(19)
          .backgroundColor(ChatUi.SEARCH_BG)
          .textAlign(TextAlign.Center)
          .onClick((): void => {
            this.sheetVisible = false;
          })
        Text(this.reportTextPending ? '提交中…' : '提交')
          .fontSize(15)
          .fontColor('#FFFFFF')
          .height(38)
          .padding({ left: 22, right: 22 })
          .borderRadius(19)
          .backgroundColor(this.reportTextInput.trim().length === 0 || this.reportTextPending ?
            '#4D6F9E' : ChatUi.ACCENT)
          .textAlign(TextAlign.Center)
          .enabled(this.reportTextInput.trim().length > 0 && !this.reportTextPending)
          .onClick((): void => {
            if (this.reportTextInput.trim().length === 0 || this.reportTextPending) {
              return;
            }
            this.reportTextPending = true;
            this.requestReport(this.reportPendingOptionId, this.reportTextInput.trim());
          })
      }
      .margin({ top: 16, bottom: 16 })
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }

  /** 会话内搜索条 + 结果面板（M6-5）：命中项点击 → jumpToMessage（复用 M6-2 跳转+高亮） */
  @Builder
  searchBar() {
    Column() {
      Row({ space: 8 }) {
        TextInput({ text: this.searchQuery, placeholder: '搜索本会话消息' })
          .layoutWeight(1)
          .height(36)
          .borderRadius(18)
          .backgroundColor(ChatUi.SEARCH_BG)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .fontSize(14)
          .placeholderColor(ChatUi.TEXT_SECONDARY)
          .placeholderFont({ size: 13 })
          .padding({ left: 14, right: 14 })
          .enterKeyType(EnterKeyType.Search)
          .onChange((value: string): void => {
            this.searchQuery = value;
          })
          .onSubmit((enterKey: EnterKeyType, event: SubmitEvent): void => {
            event.keepEditableState();
            this.runSearch();
          })
        if (this.searchPending) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(ChatUi.ACCENT)
            .margin({ left: 8, right: 8 })
        } else {
          SymbolIcon({ symbol: $r('sys.symbol.magnifyingglass'), iconSize: 16, iconColor: ChatUi.ACCENT })
            .width(34)
            .height(32)
            .onClick((): void => {
              this.runSearch();
            })
        }
        // 搜索结果导航（M7-P）：↑ N/M ↓（命中 >1 时显示）
        if (this.searchHits.length > 1) {
          Text('↑')
            .fontSize(15)
            .fontColor(ChatUi.ACCENT)
            .width(28)
            .height(32)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.navSearchHit(-1);
            })
          Text(`${this.searchHitCursor + 1}/${this.searchHits.length}`)
            .fontSize(11)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .width(34)
            .height(32)
            .textAlign(TextAlign.Center)
          Text('↓')
            .fontSize(15)
            .fontColor(ChatUi.ACCENT)
            .width(28)
            .height(32)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.navSearchHit(1);
            })
        }
        CalendarIcon({ iconSize: 17, iconColor: ChatUi.ACCENT })
          .width(30)
          .height(32)
          .onClick((): void => {
            this.showJumpToDate();
          })
        CloseIcon({ iconSize: 14, iconColor: ChatUi.TEXT_SECONDARY })
          .width(30)
          .height(32)
          .onClick((): void => {
            this.closeSearch();
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })

      if (this.searchHits.length > 0) {
        Column() {
          List() {
            ForEach(this.searchHits, (hit: SearchHit) => {
              ListItem() {
                Row({ space: 10 }) {
                  Column({ space: 2 }) {
                    Text(hit.isOutgoing ? '你' : '')
                      .fontSize(hit.isOutgoing ? 11 : 0)
                      .fontColor(ChatUi.ACCENT)
                      .height(hit.isOutgoing ? 14 : 0)
                    Text(hit.preview.length > 0 ? hit.preview : '[消息]')
                      .fontSize(13)
                      .fontColor(ChatUi.TEXT_PRIMARY)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Text(hit.timeText)
                    .fontSize(11)
                    .fontColor(ChatUi.TEXT_SECONDARY)
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                .alignItems(VerticalAlign.Center)
                .onClick((): void => {
                  const target: number = hit.messageId;
                  this.closeSearch();
                  this.jumpToMessage(target);
                })
              }
            }, (hit: SearchHit) => `${hit.messageId}_${hit.preview}`)
          }
          .width('100%')
          .constraintSize({ maxHeight: 240 })
          .scrollBar(BarState.Auto)
        }
        .width('100%')
        .backgroundColor(ChatUi.SEARCH_BG)
      } else if (this.searchDone && !this.searchPending) {
        // 已搜索且无命中（区分未搜索空态——PR17 审计 P2①）
        Text('未找到匹配消息')
          .fontSize(12)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .opacity(0.7)
          .width('100%')
          .textAlign(TextAlign.Start)
          .padding({ left: 18, top: 4, bottom: 6 })
      }
    }
    .width('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }

  /** 搜索结果间跳转（M7-P）：游标循环移动并定位 */
  private navSearchHit(delta: number): void {
    const len: number = this.searchHits.length;
    if (len === 0) {
      return;
    }
    this.searchHitCursor = (this.searchHitCursor + delta + len) % len;
    const hit: SearchHit = this.searchHits[this.searchHitCursor];
    this.jumpToMessage(hit.messageId);
  }

  private runSearch(): void {
    const query: string = this.searchQuery.trim();
    if (query.length === 0 || this.chatId === 0) {
      return;
    }
    this.searchPending = true;
    this.searchDone = false;
    this.searchSeq += 1;
    const seq: number = this.searchSeq;
    const chatId: number = this.chatId;
    MessageStore.getInstance().searchInChat(chatId, query)
      .then((messages: Array<Record<string, Object>>): void => {
        if (seq !== this.searchSeq || chatId !== this.chatId) {
          return; // PR17 审计 P1：迟到的旧请求/旧会话响应丢弃
        }
        this.searchPending = false;
        this.searchDone = true;
        this.searchHitCursor = 0;
        const hits: Array<SearchHit> = new Array<SearchHit>();
        for (const message of messages) {
          const hit: SearchHit = new SearchHit();
          hit.messageId = TdJson.readNumber(message, TdField.ID);
          if (hit.messageId === 0) {
            continue;
          }
          hit.preview = MessageContent.previewTextOf(message);
          const dateSeconds: number = TdJson.readNumber(message, TdField.DATE);
          hit.timeText = TimeFormat.formatChatListTime(dateSeconds, Date.now());
          hit.isOutgoing = message[TdField.IS_OUTGOING] === true;
          hits.push(hit);
        }
        this.searchHits = hits;
      });
  }

  /** 跳转日期（M7-E）：日期选择 → getChatMessageByDate → 定位该日最后一条消息 */
  private showJumpToDate(): void {
    this.getUIContext().showDatePickerDialog({
      start: new Date('2000-01-01'),
      end: new Date(),
      selected: new Date(),
      onDateAccept: (value: Date): void => {
        // 取当日 23:59:59（本地时区秒级）——定位到该日最后一条消息
        const endOfDay: Date = new Date(value.getFullYear(), value.getMonth(), value.getDate(),
          23, 59, 59);
        const unix: number = Math.floor(endOfDay.getTime() / 1000);
        this.queryByDate(unix);
      }
    });
  }

  private queryByDate(unixSeconds: number): void {
    if (this.chatId === 0) {
      return;
    }
    this.actionSeq += 1;
    const seq: number = this.actionSeq;
    const srcChatId: number = this.chatId;
    const extra: string = `byDate_${seq}`;
    TdUpdateRouter.getInstance().waitForExtra(extra, 10000)
      .then((update: Record<string, Object>): void => {
        // 守卫（PR33 审计 P1-1）：跳日期后换会话/更新请求，迟到响应丢弃
        if (seq !== this.actionSeq || srcChatId !== this.chatId) {
          return;
        }
        const typeObj: Object | undefined = update['@type'];
        const chatId: number = TdJson.readNumber(update, TdField.CHAT_ID);
        const id: number = TdJson.readNumber(update, TdField.ID);
        if (typeObj === TdUpdate.FOUND_MESSAGE || (chatId === this.chatId && id > 0)) {
          this.jumpToMessage(id);
          return;
        }
        this.showToast('该日期没有消息');
      })
      .catch((reason: string): void => {
        this.showToast('该日期没有消息');
      });
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_CHAT_MESSAGE_BY_DATE,
      'chat_id': this.chatId,
      'date': unixSeconds
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
  }

  private closeSearch(): void {
    this.showSearch = false;
    this.searchQuery = '';
    this.searchHits = [];
    this.searchPending = false;
    this.searchDone = false;
    this.searchSeq += 1;
    this.searchHitCursor = 0;
  }

  /** 全屏覆盖层内容（photo：pinch 缩放预览 / video：XComponent + AVPlayer / forward：转发选择器） */
  @Builder
  mediaOverlayBuilder() {
    if (this.overlayKind === OverlayKind.PHOTO) {
      MediaViewer({
        photos: this.viewerPhotos,
        startIndex: this.viewerStartIndex,
        onClose: (): void => {
          this.closeOverlay();
        },
        onDelete: (messageId: number): void => {
          // 先收查看器再走消息删除确认链（ActionMenu 挂在宿主 UIContext）
          this.closeOverlay();
          this.confirmDeleteMessage(messageId);
        }
      })
    } else if (this.overlayKind === OverlayKind.VIDEO) {
      VideoPlayCover({
        path: this.overlayVideoPath,
        title: this.overlayVideoTitle,
        onClose: (): void => {
          this.closeOverlay();
        }
      })
    } else if (this.overlayKind === OverlayKind.FORWARD) {
      ForwardPicker({
        onPick: (chatId: number): void => {
          const messageIds: Array<number> = this.forwardMessageIds;
          const fromChatId: number = this.chatId;
          this.closeOverlay();
          this.forwardMessageIds = [];
          this.exitSelection();
          if (chatId !== 0 && messageIds.length > 0) {
            MessageStore.getInstance().forwardMessages(chatId, fromChatId, messageIds);
          }
        },
        onClose: (): void => {
          this.closeOverlay();
          this.forwardMessageIds = [];
        }
      })
    }
  }

  /**
   * 打开照片查看器（M7-B1）：从当前 entries 组装照片清单（mediaKind==PHOTO 且有选中档或
   * mini），定位到点击消息（全屏查看器为 MediaViewer/MediaOverlays，PhotoPreview 已退役删除）。
   */
  private openPhotoPreview(messageId: number): void {
    const photos: Array<ViewerPhoto> = new Array<ViewerPhoto>();
    let start: number = 0;
    for (const entry of this.entries) {
      if (entry.isHeader || entry.bubble === null) {
        continue;
      }
      const b: MessageBubbleModel = entry.bubble;
      // F08：相册条目逐个纳入（albumItems 已按相册顺序拍平）
      if (b.albumItems.length > 1) {
        for (const albumItem of b.albumItems) {
          if (albumItem.kind !== 'photo' || albumItem.fileId === 0) {
            continue;
          }
          const itemPhoto: ViewerPhoto = new ViewerPhoto();
          itemPhoto.messageId = albumItem.messageId;
          itemPhoto.fileId = albumItem.fileId;
          itemPhoto.miniData = albumItem.mini.startsWith('data:')
            ? albumItem.mini.slice('data:image/jpeg;base64,'.length) : albumItem.mini;
          if (albumItem.messageId === messageId) {
            start = photos.length;
          }
          photos.push(itemPhoto);
        }
        continue;
      }
      if (b.mediaKind !== MediaKind.PHOTO) {
        continue;
      }
      const photo: ViewerPhoto = new ViewerPhoto();
      photo.messageId = b.messageId;
      photo.fileId = b.photoFileId;
      photo.miniData = b.photoMini.startsWith('data:') ? b.photoMini.slice('data:image/jpeg;base64,'.length) : b.photoMini;
      if (b.messageId === messageId) {
        start = photos.length;
      }
      photos.push(photo);
    }
    if (photos.length === 0) {
      return;
    }
    this.viewerPhotos = photos;
    this.viewerStartIndex = start;
    this.overlayKind = OverlayKind.PHOTO;
  }

  private openVideoPlayer(localPath: string, title: string): void {
    if (localPath.length === 0) {
      return;
    }
    this.overlayVideoPath = localPath;
    this.overlayVideoTitle = title.length > 0 ? title : '视频';
    this.overlayKind = OverlayKind.VIDEO;
  }

  private closeOverlay(): void {
    this.overlayKind = OverlayKind.NONE;
  }

  /**
   * 空态（M5 语义修正）：
   * - 无缓存（activateChat 尚未建缓存）或首屏/重拉在途 →「加载中…」
   *   （stale 重置清空消息后 hasMore 复位为 true，此前会被误判成「暂无消息」）；
   * - 缓存就位且已到底（canLoadOlder=false 且无消息）→「暂无消息」；
   * - 其余（既未到底也无在途请求却无消息——理论不应到达）不显示文案。
   */
  @Builder
  emptyState() {
    Column() {
      if (!this.firstPageReady || this.firstPagePending) {
        Text('加载中…')
          .fontSize(13)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .opacity(0.7)
      } else if (this.allLoaded) {
        Text('暂无消息')
          .fontSize(13)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .opacity(0.7)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  /** 未读分隔条（M7-E，官方未读条 32px 语义）：两侧细线 + 强调色文案 */
  @Builder
  unreadDivider() {
    Row({ space: 10 }) {
      Divider()
        .layoutWeight(1)
        .color(ChatUi.ACCENT)
        .strokeWidth(1)
      Text('未读消息')
        .fontSize(12)
        .fontWeight(FontWeight.Bold)
        .fontColor(ChatUi.ACCENT)
      Divider()
        .layoutWeight(1)
        .color(ChatUi.ACCENT)
        .strokeWidth(1)
    }
    .width('100%')
    .height(32)
    .padding({ left: 16, right: 16, top: 6 })
    .alignItems(VerticalAlign.Center)
  }

  /** 按天分组头（UI 打磨：左对齐小胶囊——用户反馈日期信息不要居中） */
  @Builder
  dayHeader(entry: ChatEntryModel) {
    Row() {
      Text(entry.headerText)
        .fontSize(13)
        .fontWeight(FontWeight.Normal)
        .fontColor('#FFFFFF') // msgServiceFg
        .padding({ left: 12, right: 12, top: 3, bottom: 4 })
        .borderRadius(12)
        .backgroundColor('#D5213040') // msgServiceBg（#213040 + d5 alpha，ArkTS 前置 alpha）
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 10, bottom: 4 })
  }

  /**
   * 输入区（M6-1 重构）：附件菜单（图片/文件）+ TextArea 多行 + 发送按钮。
   * - TextArea：Enter=换行（ArkUI 无法拦截默认换行插入），桌面 Ctrl+Enter=发送
   *   （KeyEvent.getModifierKeyState 判定，since 12），移动端走发送按钮；
   * - 附件 📎 bindMenu 两项：图片（PhotoViewPicker）/ 文件（DocumentViewPicker）；
   * - 草稿：切会话/销毁由 switchChat/aboutToDisappear 保存，发送成功即清（DraftStore）。
   */
  /**
   * 浮动回底钮（M7-E）：右下圆形，点击滚到底部。
   * 注意：它原先挂在包裹 List 的 Stack 里，导致该 Stack 高度吞掉输入区（输入栏被挤到窗口外，
   * dumpLayout 里查不到输入框）——改为 List 的 `.overlay()`，不参与布局测量。
   */
  @Builder
  scrollDownButton() {
    if (this.showScrollDown) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 40, height: 40 })
          .fill(ChatUi.LIST_BG)
          .shadow({ radius: 6, color: '#40000000', offsetY: 1 })
        DownIcon({ iconSize: 18, iconColor: ChatUi.TEXT_PRIMARY })
      }
      .width(40)
      .height(40)
      .margin({ right: 12, bottom: 12 })
      .onClick((): void => {
        this.scrollAfterRender(this.entries.length - 1, ScrollAlign.END);
      })
    }
  }

  @Builder
  inputBar() {
    Column() {
      // 回复引用预览条（M6-2）：发送携带 reply_to；✕ 退出回复模式
      if (this.replyToMessageId !== 0) {
        Row({ space: 8 }) {
          Column()
            .width(3)
            .height(26)
            .borderRadius(2)
            .backgroundColor(ChatUi.ACCENT)
          Text(this.replyPreviewLabel.length > 0 ? this.replyPreviewLabel : '回复消息')
            .fontSize(12)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          CloseIcon({ iconSize: 14, iconColor: ChatUi.TEXT_SECONDARY })
            .width(30)
            .height(26)
            .onClick((): void => {
              this.cancelReply();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 12, top: 4, bottom: 2 })
        .alignItems(VerticalAlign.Center)
      }
      // 编辑预览条（M6-3）：发送改调 editMessage*；✕ 退出编辑模式（原文不动）
      if (this.editMessageId !== 0) {
        Row({ space: 8 }) {
          Column()
            .width(3)
            .height(26)
            .borderRadius(2)
            .backgroundColor(ChatUi.ACCENT)
          Text('编辑消息')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(ChatUi.ACCENT)
          Text(this.editPreviewLabel)
            .fontSize(12)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          CloseIcon({ iconSize: 14, iconColor: ChatUi.TEXT_SECONDARY })
            .width(30)
            .height(26)
            .onClick((): void => {
              this.cancelEdit();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 12, top: 4, bottom: 2 })
        .alignItems(VerticalAlign.Center)
      }
      // 输入区（对齐 tdesktop compose controls：平贴面板色 radius 0，上下 9px，
      // 附件/发送 44×44 图标钮——附件灰 menuIconFg，发送蓝 windowBgActive，无圆底）
      Row({ space: 0 }) {
        Column({ space: 0 }) {
          SymbolIcon({ symbol: $r('sys.symbol.paperclip'), iconSize: 22, iconColor: ChatUi.ICON_FG }) // 附件回形针
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .bindMenu(this.attachMenu())

        TextArea({ text: this.inputText, placeholder: '输入消息...' })
          .layoutWeight(1)
          .constraintSize({ minHeight: 40, maxHeight: 120 })
          .borderRadius(0)
          .backgroundColor(Color.Transparent)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .fontSize(15)
          .caretColor(ChatUi.ACCENT)
          .placeholderColor(ChatUi.TEXT_SECONDARY)
          .placeholderFont({ size: 14 })
          .padding({ left: 4, right: 4, top: 10, bottom: 10 })
          .maxLines(5)
          .textOverflow(TextOverflow.Ellipsis)
          .onChange((value: string): void => {
            // 回声守卫：程序化改写后的第一次 onChange 携旧值（IME 组合态回流）→ 丢弃
            if (this.inputEchoGuard.length > 0 && value === this.inputEchoGuard) {
              this.inputEchoGuard = '';
              return;
            }
            this.inputEchoGuard = '';
            this.inputText = value;
            this.inputDirty = true;
            // 官方行为：开始输入即收起面板（PR24 审计 P2-①）
            if (this.panelKind !== PanelKind.NONE && value.length > 0) {
              this.panelKind = PanelKind.NONE;
            }
            this.detectMention(value);
          })
          .onKeyEvent((event: KeyEvent): void => {
            // Ctrl+Enter 发送（桌面键盘；Enter 本身换行不拦截）
            if (event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ENTER &&
              event.getModifierKeyState?.(['Ctrl']) === true) {
              this.sendCurrent();
            }
          })

        // 官方交互：输入空显示笑脸（开/关面板）+ 麦克风（M7-F2），非空切换发送钮
        if (this.inputText.trim().length === 0) {
          Column({ space: 0 }) {
            SymbolIcon({
              symbol: $r('sys.symbol.face_smiling'),
              iconSize: 23,
              iconColor: this.panelKind !== PanelKind.NONE ? ChatUi.ACCENT : ChatUi.ICON_FG
            })
          }
          .width(44)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            this.togglePanel();
          })
          // 图标自身尺寸非正方（18×24），必须用居中容器包一层：
          // 直接把 44×44 施加到自定义组件会按起始角摆放，图标整体左移 13vp
          Column({ space: 0 }) {
            SymbolIcon({ symbol: $r('sys.symbol.mic'), iconSize: 26, iconColor: ChatUi.ICON_FG })
          }
          .width(44)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            this.startRecording();
          })
        } else {
          Column({ space: 0 }) {
            SendIcon({ iconSize: 18, iconColor: ChatUi.ACCENT }) // historySendIconFg
          }
          // chat_helpers.style:1433 historySendSize size(44px,46px)——发送钮比其它图标钮高 2
          .width(44)
          .height(46)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          // F14：长按/右键发送钮 → 定时发送（官方 Schedule Message 入口）
          .bindContextMenu(this.sendButtonMenu(), ResponseType.LongPress)
          .bindContextMenu(this.sendButtonMenu(), ResponseType.RightClick)
          .onClick((): void => {
            this.sendCurrent();
          })
        }
      }
      .width('100%')
      // tdesktop chat_helpers.style:1332 historySendPadding 9px → 内容高 44 + 上下各 9
      .constraintSize({ minHeight: 44, maxHeight: 158 })
      .padding({ left: 2, right: 2, top: 9, bottom: 9 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .backgroundColor(ChatUi.INPUT_BG)
  }

  // ---------------- 位置 / 联系人（F06） ----------------

  /**
   * 发送当前位置：申请定位权限（首次弹窗）→ getCurrentLocation(一次) → sendLocation。
   * 权限被拒/定位失败一律 toast 提示，不静默失败。
   */
  private async sendCurrentLocation(): Promise<void> {
    if (this.chatId === 0) {
      return;
    }
    const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(context,
        ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION'] as Array<Permissions>);
      let granted: boolean = false;
      for (let i: number = 0; i < result.authResults.length; i++) {
        if (result.authResults[i] === 0) {
          granted = true;
          break;
        }
      }
      if (!granted) {
        this.showToast('需要定位权限才能发送位置');
        return;
      }
      const request: geoLocationManager.CurrentLocationRequest = {
        priority: geoLocationManager.LocationRequestPriority.FIRST_FIX,
        scenario: geoLocationManager.LocationRequestScenario.UNSET,
        maxAccuracy: 0,
        timeoutMs: 8000
      };
      const location: geoLocationManager.Location = await geoLocationManager.getCurrentLocation(request);
      hilog.info(0x0012, 'ChatPanel', 'sendCurrentLocation ok: acc=%{public}d', Math.round(location.accuracy));
      const promise: Promise<void> = MessageStore.getInstance().sendLocation(
        this.chatId, location.latitude, location.longitude);
      promise.then((): void => {
      }).catch((err: Error): void => {
        this.showToast(`发送位置失败：${err.message}`);
      });
    } catch (err) {
      const be: BusinessError = err as BusinessError;
      hilog.warn(0x0012, 'ChatPanel', 'sendCurrentLocation failed: %{public}d', be.code);
      this.showToast('定位失败，请检查系统定位开关');
    }
  }

  private openSendContact(): void {
    this.contactFirstName = '';
    this.contactLastName = '';
    this.contactPhone = '';
    this.contactSending = false;
    this.sheetMode = CONTACT_SHEET_MODE;
    this.sheetVisible = true;
  }

  private submitContact(): void {
    if (this.contactSending || this.contactPhone.trim().length === 0 || this.chatId === 0) {
      return;
    }
    this.contactSending = true;
    const promise: Promise<void> = MessageStore.getInstance().sendContact(
      this.chatId, this.contactPhone.trim(), this.contactFirstName.trim(), this.contactLastName.trim());
    promise.then((): void => {
      this.contactSending = false;
      this.sheetVisible = false;
      this.sheetMode = '';
    }).catch((err: Error): void => {
      this.contactSending = false;
      this.showToast(`发送联系人失败：${err.message}`);
    });
  }

  /** 发送联系人表单（名/姓/电话） */
  @Builder
  sendContactSheet() {
    Column({ space: 10 }) {
      Text('分享联系人')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .margin({ top: 8 })
      TextInput({ text: this.contactFirstName, placeholder: '名字' })
        .height(44)
        .backgroundColor(ChatUi.SEARCH_BG)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .placeholderColor(ChatUi.TEXT_SECONDARY)
        .borderRadius(10)
        .onChange((value: string): void => {
          this.contactFirstName = value;
        })
      TextInput({ text: this.contactLastName, placeholder: '姓氏' })
        .height(44)
        .backgroundColor(ChatUi.SEARCH_BG)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .placeholderColor(ChatUi.TEXT_SECONDARY)
        .borderRadius(10)
        .onChange((value: string): void => {
          this.contactLastName = value;
        })
      TextInput({ text: this.contactPhone, placeholder: '电话号码' })
        .height(44)
        .type(InputType.PhoneNumber)
        .backgroundColor(ChatUi.SEARCH_BG)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .placeholderColor(ChatUi.TEXT_SECONDARY)
        .borderRadius(10)
        .onChange((value: string): void => {
          this.contactPhone = value;
        })
      Row() {
        Blank()
        Text(this.contactSending ? '发送中…' : '发送')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.contactPhone.trim().length > 0 && !this.contactSending
            ? ChatUi.ACCENT : ChatUi.TEXT_SECONDARY)
          .onClick((): void => {
            this.submitContact();
          })
      }
      .width('100%')
      .margin({ bottom: 10 })
    }
    .width('100%')
    .padding({ left: 20, right: 20 })
    .alignItems(HorizontalAlign.Start)
  }

  // ---------------- 创建投票（F05） ----------------

  private openCreatePoll(): void {
    this.pollQuestion = '';
    this.pollOptionInputs = ['', ''];
    this.pollAnonymous = true;
    this.pollMultiple = false;
    this.pollSending = false;
    this.sheetMode = POLL_SHEET_MODE;
    this.sheetVisible = true;
  }

  private pollOptionsValid(): boolean {
    let filled: number = 0;
    for (const option of this.pollOptionInputs) {
      if (option.trim().length > 0) {
        filled++;
      }
    }
    return this.pollQuestion.trim().length > 0 && filled >= 2;
  }

  private submitPoll(): void {
    if (this.pollSending || !this.pollOptionsValid() || this.chatId === 0) {
      return;
    }
    const options: Array<string> = [];
    for (const option of this.pollOptionInputs) {
      const text: string = option.trim();
      if (text.length > 0) {
        options.push(text);
      }
    }
    this.pollSending = true;
    const promise: Promise<void> = MessageStore.getInstance().sendPoll(
      this.chatId, this.pollQuestion.trim(), options, this.pollAnonymous, this.pollMultiple);
    promise.then((): void => {
      this.pollSending = false;
      this.sheetVisible = false;
      this.sheetMode = '';
    }).catch((err: Error): void => {
      this.pollSending = false;
      this.showToast(`创建投票失败：${err.message}`);
    });
  }

  /** 创建投票表单（问题 + 选项增删 + 匿名/多选） */
  @Builder
  createPollSheet() {
    Column({ space: 10 }) {
      Text('创建投票')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .margin({ top: 8 })
      TextInput({ text: this.pollQuestion, placeholder: '提问' })
        .height(44)
        .backgroundColor(ChatUi.SEARCH_BG)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .fontSize(15)
        .placeholderColor(ChatUi.TEXT_SECONDARY)
        .borderRadius(10)
        .onChange((value: string): void => {
          this.pollQuestion = value;
        })
      ForEach(this.pollOptionInputs, (option: string, index: number): void => {
        Row({ space: 8 }) {
          TextInput({ text: option, placeholder: `选项 ${index + 1}` })
            .layoutWeight(1)
            .height(40)
            .backgroundColor(ChatUi.SEARCH_BG)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .fontSize(15)
            .placeholderColor(ChatUi.TEXT_SECONDARY)
            .borderRadius(10)
            .onChange((value: string): void => {
              const next: Array<string> = this.pollOptionInputs.slice();
              next[index] = value;
              this.pollOptionInputs = next;
            })
          if (this.pollOptionInputs.length > 2) {
            Text('✕')
              .fontSize(15)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .width(28)
              .textAlign(TextAlign.Center)
              .onClick((): void => {
                const next: Array<string> = this.pollOptionInputs.slice();
                next.splice(index, 1);
                this.pollOptionInputs = next;
              })
          }
        }
        .width('100%')
      }, (option: string, index: number) => `poll_option_${index}`)
      if (this.pollOptionInputs.length < 10) {
        Text('+ 添加选项')
          .fontSize(14)
          .fontColor(ChatUi.ACCENT)
          .onClick((): void => {
            const next: Array<string> = this.pollOptionInputs.slice();
            next.push('');
            this.pollOptionInputs = next;
          })
      }
      Row({ space: 16 }) {
        Row({ space: 6 }) {
          Toggle({ type: ToggleType.Checkbox, isOn: this.pollAnonymous })
            .onChange((isOn: boolean): void => {
              this.pollAnonymous = isOn;
            })
          Text('匿名')
            .fontSize(14)
            .fontColor(ChatUi.TEXT_PRIMARY)
        }
        Row({ space: 6 }) {
          Toggle({ type: ToggleType.Checkbox, isOn: this.pollMultiple })
            .onChange((isOn: boolean): void => {
              this.pollMultiple = isOn;
            })
          Text('多选')
            .fontSize(14)
            .fontColor(ChatUi.TEXT_PRIMARY)
        }
        Blank()
        Text(this.pollSending ? '创建中…' : '创建')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pollOptionsValid() && !this.pollSending ? ChatUi.ACCENT : ChatUi.TEXT_SECONDARY)
          .onClick((): void => {
            this.submitPoll();
          })
      }
      .width('100%')
      .margin({ bottom: 10 })
    }
    .width('100%')
    .padding({ left: 20, right: 20 })
    .alignItems(HorizontalAlign.Start)
  }

  /** 附件菜单（M6-1）：图片 / 文件 */
  @Builder
  attachMenu() {
    Menu() {
      MenuItem({ content: '图片' })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.selectPhoto();
        })
      MenuItem({ content: '文件' })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.selectDocument();
        })
      MenuItem({ content: '投票' })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.openCreatePoll();
        })
      MenuItem({ content: '位置' })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.sendCurrentLocation();
        })
      MenuItem({ content: '联系人' })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.openSendContact();
        })
    }
    .backgroundColor(ChatUi.LIST_BG)
    .radius(ChatUi.MENU_RADIUS)
  }

  // ---------------- 数据与滚动 ----------------

  private loadOlder(): void {
    if (this.chatId === 0) {
      return;
    }
    MessageStore.getInstance().loadOlder(this.chatId);
  }

  private sendCurrent(): void {
    const text: string = this.inputText.trim();
    if (text.length === 0 || this.chatId === 0) {
      return;
    }
    // 编辑模式（M6-3）：分流 editMessageText / editMessageCaption；失败 toast 透传服务端错误
    if (this.editMessageId !== 0) {
      const editId: number = this.editMessageId;
      const isCaption: boolean = this.editIsCaption;
      const showAbove: boolean = this.editShowAbove;
      this.cancelEdit();
      this.applyProgrammaticInput('');
      const promise: Promise<void> = isCaption
        ? MessageStore.getInstance().editMessageCaption(this.chatId, editId, text, showAbove)
        : MessageStore.getInstance().editMessageText(this.chatId, editId, text);
      promise.catch((reason: string): void => {
        this.showToast(reason.length > 0 ? reason : '编辑失败');
      });
      return;
    }
    MessageStore.getInstance().sendText(this.chatId, text, this.replyToMessageId);
    // 守卫旧文本防发送清空后的 IME 回声（PR13 审计 P1-2）
    this.applyProgrammaticInput('');
    this.clearMentions(); // 发送后浮层残留+空输入误插防护（PR26 审计 P2-1）
    // 发送成功即清本地草稿（云端草稿由 sendText 的 clear_draft 顺带清理）与回复模式
    DraftStore.getInstance().clear(this.chatId);
    this.replyToMessageId = 0;
    this.replyPreviewLabel = '';
  }

  // ---------------- 消息操作（M6-2） ----------------

  /** 进入回复模式：预览条 = 发送方名 + 消息单行预览（模型数据自当前 entries 查找）。
   *  与编辑互斥：进入回复清编辑态 */
  private startReply(messageId: number): void {
    const bubble: MessageBubbleModel | null = this.findBubbleModel(messageId);
    if (bubble === null) {
      return;
    }
    this.cancelEdit();
    this.replyToMessageId = messageId;
    const senderName: string = this.senderLabelOf(bubble);
    const preview: string = bubble.text.length > 0 ? bubble.text.replace(/\s+/g, ' ').trim() :
      (bubble.caption.length > 0 ? bubble.caption : bubble.placeholder);
    const previewText: string = preview.length > 0 ? preview : '消息';
    const clipped: string = previewText.length > 40 ? `${previewText.slice(0, 40)}…` : previewText;
    this.replyPreviewLabel = `${senderName}：${clipped}`;
  }

  private cancelReply(): void {
    this.replyToMessageId = 0;
    this.replyPreviewLabel = '';
  }

  // ---------------- 编辑与转发（M6-3） ----------------

  /** 进入编辑模式：文本消息走 editMessageText；媒体消息按 caption 走 editMessageCaption
   *  （show_caption_above_media 自原 content 透传——schema 必填，漏传会改变 caption 位置） */
  private startEdit(messageId: number): void {
    const message: Record<string, Object> | null =
      MessageStore.getInstance().getMessageById(this.chatId, messageId);
    if (message === null) {
      return;
    }
    const bubble: MessageBubbleModel | null = this.findBubbleModel(messageId);
    const original: string = bubble !== null ? (bubble.text.length > 0 ? bubble.text : bubble.caption) : '';
    this.editIsCaption = original.length > 0 && bubble !== null && bubble.text.length === 0;
    const content: Record<string, Object> | null = TdJson.asRecord(message[TdField.CONTENT]);
    this.editShowAbove = MessageContent.showCaptionAboveOf(content);
    this.editMessageId = messageId;
    const clipped: string = original.length > 40 ? `${original.slice(0, 40)}…` : original;
    this.editPreviewLabel = clipped;
    // 记住编辑前草稿：取消编辑时还原（发送路径发送成功后另行清空，不受影响）
    this.preEditDraft = this.inputText;
    // 回复与编辑互斥：进入编辑清回复态（反之亦然）
    this.replyToMessageId = 0;
    this.replyPreviewLabel = '';
    this.applyProgrammaticInput(original);
  }

  private cancelEdit(): void {
    // 仅在编辑态还原草稿（startReply 也会调本方法，非编辑态不得动输入框）；
    // sendCurrent 编辑分支随后 applyProgrammaticInput('') 再清空，不受影响
    if (this.editMessageId !== 0) {
      this.applyProgrammaticInput(this.preEditDraft);
    }
    this.preEditDraft = '';
    this.editMessageId = 0;
    this.editPreviewLabel = '';
    this.editIsCaption = false;
    this.editShowAbove = false;
  }

  /**
   * reaction 选择器（M7-D1 v1：ActionMenu ≤6 钮——官方默认集前 6；自定义面板挂后续）。
   * 可用集：chat.available_reactions=Some 取前 6 emoji；Default/All/缺失→内置默认集。
   */
  private openReactionPicker(messageId: number): void {
    // showActionMenu buttons 为定长 6 元组（PromptAction d.ts）——按可用集填充，缺槽 undefined；
    // 移除自己的反应由点击已选 chip 承担（MessageBubble chips 行）
    const list: Array<string> = this.availableReactions();
    const b0: promptAction.Button = { text: list[0], color: ChatUi.TEXT_PRIMARY };
    const b1: promptAction.Button | undefined = list.length > 1 ? { text: list[1], color: ChatUi.TEXT_PRIMARY } : undefined;
    const b2: promptAction.Button | undefined = list.length > 2 ? { text: list[2], color: ChatUi.TEXT_PRIMARY } : undefined;
    const b3: promptAction.Button | undefined = list.length > 3 ? { text: list[3], color: ChatUi.TEXT_PRIMARY } : undefined;
    const b4: promptAction.Button | undefined = list.length > 4 ? { text: list[4], color: ChatUi.TEXT_PRIMARY } : undefined;
    const b5: promptAction.Button | undefined = list.length > 5 ? { text: list[5], color: ChatUi.TEXT_PRIMARY } : undefined;
    this.getUIContext().getPromptAction().showActionMenu({
      title: '选择反应',
      buttons: [b0, b1, b2, b3, b4, b5]
    }).then((result: promptAction.ActionMenuSuccessResponse): void => {
      if (result.index < 0 || result.index >= list.length) {
        return;
      }
      MessageStore.getInstance().setReaction(this.chatId, messageId, list[result.index]);
    }).catch((): void => {
    });
  }

  /** chat.available_reactions → v1 可用 emoji 列表（≤6） */
  private availableReactions(): Array<string> {
    const defaults: Array<string> = ['👍', '❤️', '🔥', '🥳', '👎', '😍'];
    const chat: Record<string, Object> | undefined = ChatListStore.getInstance().getChat(this.chatId);
    if (chat === undefined) {
      return defaults;
    }
    const avail: Record<string, Object> | null = TdJson.asRecord(chat[TdField.AVAILABLE_REACTIONS]);
    if (avail === null) {
      return defaults;
    }
    const typeObj: Object | undefined = avail['@type'];
    if (typeObj === TdType.CHAT_AVAILABLE_SOME) {
      const listObj: Object | undefined = avail[TdField.REACTIONS];
      if (Array.isArray(listObj)) {
        const list: Array<Object> = listObj as Array<Object>;
        const out: Array<string> = new Array<string>();
        for (const item of list) {
          const reaction: Record<string, Object> | null = TdJson.asRecord(item);
          if (reaction === null) {
            continue;
          }
          const emojiObj: Object | undefined = reaction[TdField.EMOJI];
          if (typeof emojiObj === 'string' && emojiObj.length > 0) {
            out.push(emojiObj);
          }
          if (out.length >= 6) {
            break;
          }
        }
        if (out.length > 0) {
          return out;
        }
      }
    }
    return defaults; // All/Default/未知 → 内置默认集
  }

  /** 打开转发目标选择器（覆盖层内选定后 forwardMessages；M7-D3 支持批量） */
  private openForwardPicker(messageIds: Array<number>): void {
    this.forwardMessageIds = messageIds;
    this.overlayKind = OverlayKind.FORWARD;
  }

  // ---------------- 多选批量（M7-D3） ----------------

  /** 从一条消息进入多选模式（气泡菜单「多选」入口） */
  private enterSelection(messageId: number): void {
    if (messageId <= 0) {
      return;
    }
    this.selectionMode = true;
    this.selectedIds = [messageId];
    this.rebuild();
  }

  /** 切换选中（仅正数服务端消息可勾选；乐观占位/失败态排除） */
  private toggleSelect(messageId: number): void {
    if (messageId <= 0) {
      return;
    }
    const index: number = this.selectedIds.indexOf(messageId);
    const next: Array<number> = this.selectedIds.slice();
    if (index >= 0) {
      next.splice(index, 1);
    } else {
      next.push(messageId);
    }
    this.selectedIds = next;
    this.rebuild();
  }

  /** 退出多选（取消/转发完成/删除完成/切会话） */
  private exitSelection(): void {
    if (!this.selectionMode && this.selectedIds.length === 0) {
      return;
    }
    this.selectionMode = false;
    this.selectedIds = [];
    this.rebuild();
  }

  /** 批量删除（沿单条 ActionMenu 三选语义；乐观移除由 MessageStore 承担） */
  private confirmDeleteSelected(): void {
    const ids: Array<number> = this.selectedIds.filter((id: number): boolean => id > 0);
    if (ids.length === 0) {
      return;
    }
    showDeleteMessagesMenu(this.getUIContext(), `删除 ${ids.length} 条消息？`, (revokeForAll: boolean): void => {
      MessageStore.getInstance().deleteMessages(this.chatId, ids, revokeForAll);
      this.exitSelection();
    });
  }

  /** 批量转发入口（关闭多选进入目标选择器） */
  private forwardSelected(): void {
    const ids: Array<number> = this.selectedIds.filter((id: number): boolean => id > 0);
    if (ids.length === 0) {
      return;
    }
    this.exitSelection();
    this.openForwardPicker(ids);
  }

  // ---------------- @mention 补全（M7-A3） ----------------

  /** 检测输入尾部 @关键词（≥1 字符；仅群聊；私聊无提及语义） */
  private detectMention(value: string): void {
    if (this.mentionTimer >= 0) {
      clearTimeout(this.mentionTimer);
      this.mentionTimer = -1;
    }
    const at: number = value.lastIndexOf('@');
    const group: boolean = this.chatId !== 0 && !ChatListStore.getInstance().isPrivateChat(this.chatId);
    if (at < 0 || at === value.length - 1 || !group) {
      this.clearMentions();
      return;
    }
    const keyword: string = value.slice(at + 1);
    if (keyword.indexOf(' ') >= 0 || keyword.length > 20) {
      this.clearMentions();
      return;
    }
    this.mentionTimer = setTimeout((): void => {
      this.mentionTimer = -1;
      this.refreshMentions(keyword);
    }, 250);
  }

  private clearMentions(): void {
    if (this.mentionTimer >= 0) {
      clearTimeout(this.mentionTimer); // 切会话清防抖（PR26 审计 P2-2：串台）
      this.mentionTimer = -1;
    }
    this.mentionSeq += 1; // 在途请求作废
    this.mentionUserIds = [];
    this.mentionNames = [];
    this.mentionUsernames = [];
  }

  /** 防抖查询：searchChatMembers(chatMembersFilterMention) → 命中 ≤6 */
  private refreshMentions(keyword: string): void {
    if (this.chatId === 0) {
      return;
    }
    this.mentionSeq += 1;
    const seq: number = this.mentionSeq;
    const extra: string = `mention_${this.mentionSeq}`;
    TdUpdateRouter.getInstance().waitForExtra(extra, 10000)
      .then((update: Record<string, Object>): void => {
        if (seq !== this.mentionSeq) {
          return; // 迟到响应丢弃
        }
        const typeObj: Object | undefined = update['@type'];
        if (typeObj !== TdType.RESULT_CHAT_MEMBERS) {
          return;
        }
        const membersObj: Object | undefined = update[TdField.MEMBERS];
        const ids: Array<number> = [];
        const names: Array<string> = [];
        const usernames: Array<string> = [];
        if (Array.isArray(membersObj)) {
          const members: Array<Object> = membersObj as Array<Object>;
          for (const item of members) {
            if (ids.length >= 6) {
              break;
            }
            const member: Record<string, Object> | null = TdJson.asRecord(item);
            if (member === null) {
              continue;
            }
            const sender: Record<string, Object> | null = TdJson.asRecord(member[TdField.MEMBER_ID]);
            if (sender === null || sender['@type'] !== TdType.MESSAGE_SENDER_USER) {
              continue;
            }
            const uid: number = TdJson.readNumber(sender, TdField.USER_ID);
            if (uid === 0) {
              continue;
            }
            const username: string = UserStore.getInstance().usernameOf(uid);
            if (username.length === 0) {
              UserStore.getInstance().ensureUser(uid); // 异步补齐，下一轮命中
              continue;
            }
            const name: string = UserStore.getInstance().displayName(uid);
            ids.push(uid);
            names.push(name.length > 0 ? name : `@${username}`);
            usernames.push(username);
          }
        }
        this.mentionUserIds = ids;
        this.mentionNames = names;
        this.mentionUsernames = usernames;
      })
      .catch((reason: string): void => {
        // 超时静默
      });
    const filter: Record<string, Object> = { ['@type']: TdType.CHAT_MEMBERS_FILTER_MENTION };
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEARCH_CHAT_MEMBERS,
      'chat_id': this.chatId,
      'query': keyword,
      'limit': 6,
      'filter': filter
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
  }

  /** 插入 @username（v1 追加末尾 + 空格；光标处插入挂已知限制） */
  private insertMention(index: number): void {
    if (index < 0 || index >= this.mentionUsernames.length) {
      return;
    }
    const username: string = this.mentionUsernames[index];
    const next: string = this.inputText.slice(0, this.inputText.lastIndexOf('@')) +
      `@${username} `;
    this.applyProgrammaticInput(next);
    this.clearMentions();
  }

  /** 置顶动作后置（M7-D2）：宿主重查置顶条回调（ChatPanel 注入） */
  onPinAction: () => void = (): void => {
  };
  /** 跳转请求消费回调（M7-D2：宿主归零 jumpRequest） */
  onJumpConsumed: () => void = (): void => {
  };

  // ---------------- 语音录制（M7-F2） ----------------

  private formatRecordingTime(sec: number): string {
    const minutes: number = Math.floor(sec / 60);
    const rest: number = sec % 60;
    return `${minutes}:${rest < 10 ? '0' : ''}${rest}`;
  }

  /** 开始录制：麦克风授权 → avRecorder 启动；拒绝/失败 toast 降级 */
  private async startRecording(): Promise<void> {
    if (this.chatId === 0) {
      return;
    }
    const hostContext: Object | undefined = this.getUIContext().getHostContext();
    if (hostContext === undefined) {
      return;
    }
    const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
    const granted: boolean = await this.voiceRecorder.requestPermission(context);
    if (!granted) {
      this.showToast('需要麦克风权限才能录制语音');
      return;
    }
    const ok: boolean = await this.voiceRecorder.start(context);
    if (!ok) {
      this.showToast('录音启动失败');
    }
  }

  private cancelRecording(): void {
    this.voiceRecorder.cancel();
    this.recordingState = VoiceRecorderState.IDLE;
  }

  private stopRecordingAndSend(): void {
    const chatId: number = this.chatId; // 快照（PR35 审计 P2-3：发送窗口切会话竞态）
    this.voiceRecorder.stop().then((recording: VoiceRecording | null): void => {
      if (recording === null) {
        this.showToast('录音失败');
        this.recordingState = VoiceRecorderState.IDLE;
        return;
      }
      // F29：先算波形再发（TDLib 不生成波形）；提取失败降级为空串，不阻塞发送
      VoiceWaveform.extract(recording.path).then((waveform: string): void => {
        MessageStore.getInstance().sendVoiceNote(chatId, recording.path, recording.durationSec, waveform);
        this.recordingState = VoiceRecorderState.IDLE;
      });
    });
  }

  /** 面板开关（M7-A1）：展开时收起软键盘（focusController 清焦，失败静默） */
  private togglePanel(): void {
    if (this.panelKind === PanelKind.NONE) {
      try {
        this.getUIContext().getFocusController().clearFocus();
      } catch (err) {
        // 收焦失败（API/时机）：面板仍展开，键盘悬浮为已知限制
      }
      this.panelKind = PanelKind.EMOJI;
      StickerStore.getInstance().ensureBase(); // 贴纸 tab 数据预取（A2）
    } else {
      this.closePanel();
    }
  }

  private closePanel(): void {
    this.panelKind = PanelKind.NONE;
  }

  /**
   * 内联键盘按钮分发（F12）：
   *  - callback → getCallbackQueryAnswer，按应答 text/url/show_alert 展示；
   *  - url → 系统浏览器；
   *  - copy → 剪贴板；
   *  - 其它（switchInline / webApp / buy / loginUrl …）→ 暂不支持提示。
   */
  private handleBotButton(messageId: number, button: BotButton): void {
    if (button.kind === BotButtonKind.URL) {
      LinkLauncher.open(getContext(this) as common.UIAbilityContext, button.payload);
      return;
    }
    if (button.kind === BotButtonKind.COPY) {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, button.payload);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        this.showToast('已复制');
      }).catch((): void => {
        this.showToast('复制失败');
      });
      return;
    }
    if (button.kind !== BotButtonKind.CALLBACK) {
      this.showToast('暂不支持该按钮类型');
      return;
    }
    MessageStore.getInstance().callbackQuery(this.chatId, messageId, button.payload).then(
      (answer: CallbackAnswer): void => {
        if (answer.showAlert && answer.text.length > 0) {
          this.getUIContext().showAlertDialog({
            message: answer.text,
            confirm: {
              value: '确定',
              action: (): void => {
              }
            }
          });
        } else if (answer.text.length > 0) {
          this.showToast(answer.text);
        }
        if (answer.url.length > 0) {
          LinkLauncher.open(getContext(this) as common.UIAbilityContext, answer.url);
        }
      }).catch((reason: string): void => {
        this.showToast(reason);
      });
  }

  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({
      message: message,
      duration: 2500
    });
  }

  /** 引用条发送方名：自己 = 「你」；对方 = 会话标题（群聊精确到发送人挂 M7 用户体系） */
  private senderLabelOf(bubble: MessageBubbleModel): string {
    if (bubble.isOutgoing) {
      return '你';
    }
    const title: string = ChatListStore.getInstance().getTitle(this.chatId);
    return title.length > 0 ? title : '成员';
  }

  /**
   * 投票提交（F05）：setPollAnswer(poll_id, option_ids)；option_ids 空 = 收回投票。
   * 结果不在此乐观更新——TDLib 会推 updateMessageContent，气泡经 pollKey 重建。
   */
  private votePoll(messageId: number, poll: PollModel, optionIds: Array<number>): void {
    hilog.info(0x0012, 'ChatPanel', 'votePoll tap: pollId=%{public}s msg=%{public}d ids=%{public}s',
      poll.pollId, messageId, optionIds.join(','));
    if (poll.pollId.length === 0) {
      return;
    }
    const promise: Promise<void> = MessageStore.getInstance().votePoll(
      this.chatId, messageId, poll.pollId, optionIds);
    promise.then((): void => {

    }).catch((err: Error): void => {
      this.showToast(`投票失败：${err.message}`);
    });
  }

  private findBubbleModel(messageId: number): MessageBubbleModel | null {
    for (const entry of this.entries) {
      if (entry.bubble !== null && entry.bubble.messageId === messageId) {
        return entry.bubble;
      }
    }
    return null;
  }

  /** 删除消息：ActionMenu 三选（仅自己 / 所有人 / 取消）；乐观移除由 MessageStore 承担 */
  /** 举报入口：首调 reportChat（option_id/text 空）→ 三态响应驱动 */
  private startReport(messageId: number): void {
    this.reportMessageId = messageId;
    this.reportPendingOptionId = '';
    this.requestReport('');
  }

  /** reportChat 二次调用；optionId 为空 = 首调取原因列表 */
  private requestReport(optionId: string, text: string = ''): void {
    const ids: Array<number> = [this.reportMessageId];
    MessageStore.getInstance().reportChat(this.chatId, ids, optionId, text)
      .then((result: Record<string, Object>): void => {
        const typeObj: Object | undefined = result['@type'];
        const type: string = typeof typeObj === 'string' ? typeObj : '';
        if (type === 'reportChatResultOptionRequired') {
          this.reportTitle = typeof result['title'] === 'string' ? result['title'] as string : '请选择举报原因';
          this.reportOptions = this.parseReportOptions(result['options']);
          if (this.reportOptions.length > 0) {
            this.sheetMode = REPORT_SHEET_MODE;
            this.sheetVisible = true;
          }
        } else if (type === 'reportChatResultTextRequired') {
          const optIdObj: Object | undefined = result['option_id'];
          const optId: string = typeof optIdObj === 'string' ? optIdObj as string : optionId;
          const optional: boolean = result['is_optional'] === true;
          if (optional) {
            this.requestReport(optId); // 说明可空：带 option_id 直接提交
          } else {
            // F31：必填说明 → 弹输入层（官方 tdesktop 同为「填写举报说明」弹窗）
            this.reportPendingOptionId = optId;
            this.reportTextInput = '';
            this.sheetMode = REPORT_TEXT_SHEET_MODE;
            this.sheetVisible = true;
          }
        } else if (type === 'reportChatResultOk') {
          this.sheetVisible = false;
          this.reportTextPending = false;
          this.showToast('感谢举报');
        } else {
          this.sheetVisible = false;
          this.showToast('举报失败');
        }
      })
      .catch((reason: string): void => {
        this.reportTextPending = false;
        if (reason.includes('report')) {
          this.reportBlocked = true;
          this.sheetVisible = false;
          this.showToast('该会话不支持举报');
          return;
        }
        this.showToast(reason.length > 0 ? reason : '举报失败');
      });
  }

  private parseReportOptions(raw: Object | undefined): Array<ReportOptionItem> {
    const items: Array<ReportOptionItem> = new Array<ReportOptionItem>();
    if (!Array.isArray(raw)) {
      return items;
    }
    for (const entry of raw as Array<Object>) {
      if (typeof entry !== 'object' || entry === null) {
        continue;
      }
      const rec: Record<string, Object> = entry as Record<string, Object>;
      const item: ReportOptionItem = new ReportOptionItem();
      const idObj: Object | undefined = rec['id'];
      const textObj: Object | undefined = rec['text'];
      item.id = typeof idObj === 'string' ? idObj as string : '';
      item.text = typeof textObj === 'string' ? textObj as string : '';
      if (item.id.length > 0) {
        items.push(item);
      }
    }
    return items;
  }

  /** 原因点选：带 option_id 二次调用 */
  private pickReportOption(opt: ReportOptionItem): void {
    this.reportPendingOptionId = opt.id;
    this.requestReport(opt.id);
  }

  /** 翻译：取消息正文 → translateText(系统语言) → 译文面板 */
  private translateMessage(messageId: number): void {
    let text: string = '';
    for (const entry of this.entries) {
      if (entry.bubble !== null && entry.bubble.messageId === messageId) {
        const b: MessageBubbleModel = entry.bubble;
        text = b.text.length > 0 ? b.text : b.caption;
        break;
      }
    }
    if (text.length === 0) {
      return;
    }
    const lang: string = this.translateTargetLang.length > 0 ? this.translateTargetLang : this.systemLanguageCode();
    this.translateSourceText = text;
    this.translateSourcePreview = ''; // 整条翻译：消息本体在屏上，无需预览
    this.sheetMode = TRANSLATE_SHEET_MODE;
    this.sheetVisible = true;
    this.requestTranslation(lang);
  }

  /** F30 选区翻译：以选中片段为原文复用译文面板（面板内展示原文预览供确认翻的是选区） */
  private translateSelection(text: string): void {
    const trimmed: string = text.trim();
    if (trimmed.length === 0) {
      return;
    }
    const lang: string = this.translateTargetLang.length > 0 ? this.translateTargetLang : this.systemLanguageCode();
    this.translateSourceText = trimmed;
    this.translateSourcePreview = trimmed;
    this.sheetMode = TRANSLATE_SHEET_MODE;
    this.sheetVisible = true;
    this.requestTranslation(lang);
  }

  /** 目标语言：取系统语言主标签（zh-Hans → zh；失败回退 en） */
  private systemLanguageCode(): string {
    try {
      const lang: string = i18n.System.getSystemLanguage();
      const primary: string = lang.split('-')[0].toLowerCase();
      return primary.length > 0 ? primary : 'en';
    } catch (err) {
      return 'en';
    }
  }

  /** 已读时间：getMessageReadDate 五态 → toast */
  private requestReadInfo(messageId: number): void {
    MessageStore.getInstance().getMessageReadDate(this.chatId, messageId)
      .then((result: Record<string, Object>): void => {
        const typeObj: Object | undefined = result['@type'];
        const type: string = typeof typeObj === 'string' ? typeObj : '';
        let label: string = '读取状态未知';
        if (type === 'messageReadDateRead') {
          const secObj: Object | undefined = result['read_date'];
          const sec: number = typeof secObj === 'number' ? secObj as number : 0;
          label = `已读于 ${this.formatReadTime(sec)}`;
        } else if (type === 'messageReadDateUnread') {
          label = '未读';
        } else if (type === 'messageReadDateTooOld') {
          label = '消息过旧，无法查询已读时间';
        } else if (type === 'messageReadDateUserPrivacyRestricted') {
          label = '对方隐私设置不允许查看已读时间';
        } else if (type === 'messageReadDateMyPrivacyRestricted') {
          label = '你的隐私设置不允许查看已读时间';
        }
        this.showToast(label);
      })
      .catch((reason: string): void => {
        // 1.8.63 对过旧消息以 error 返回（Message is too old），而非 messageReadDateTooOld
        if (reason.toLowerCase().includes('too old')) {
          this.showToast('消息过旧，无法查询已读时间');
          return;
        }
        this.showToast(reason.length > 0 ? reason : '查询失败');
      });
  }

  private formatReadTime(seconds: number): string {
    if (seconds <= 0) {
      return '未知时间';
    }
    return TimeFormat.formatDateTime(seconds);
  }

  private confirmDeleteMessage(messageId: number): void {
    showDeleteMessagesMenu(this.getUIContext(), '删除消息？', (revokeForAll: boolean): void => {
      MessageStore.getInstance().deleteMessages(this.chatId, [messageId], revokeForAll);
    });
  }

  /**
   * 跳转定位：已加载 → 滚动居中 + 高亮；未加载 → loadAroundMessage 拉上下文后
   * 由 pendingJumpId 在 rebuild 尾部自动补跳。
   */
  private jumpToMessage(messageId: number): void {
    if (messageId <= 0 || this.chatId === 0) {
      return;
    }
    const index: number = this.indexOfMessage(messageId);
    if (index >= 0) {
      this.scrollAfterRender(index, ScrollAlign.CENTER);
      this.flashHighlight(messageId);
      return;
    }
    this.pendingJumpId = messageId;
    MessageStore.getInstance().loadAroundMessage(this.chatId, messageId);
  }

  /** entries 中定位气泡条目下标（key 前缀 m<id>_ 匹配；分组头跳过） */
  private indexOfMessage(messageId: number): number {
    const prefix: string = `m${messageId}_`;
    for (let i: number = 0; i < this.entries.length; i++) {
      const entry: ChatEntryModel = this.entries[i];
      if (!entry.isHeader && entry.key.startsWith(prefix)) {
        return i;
      }
    }
    return -1;
  }

  /** 高亮 2.5s 后自动消退（先 rebuild 应用高亮背景，到期再 rebuild 还原） */
  private flashHighlight(messageId: number): void {
    this.highlightMessageId = messageId;
    this.rebuild();
    if (this.highlightTimer >= 0) {
      clearTimeout(this.highlightTimer);
    }
    this.highlightTimer = setTimeout((): void => {
      this.highlightMessageId = 0;
      this.rebuild();
    }, 2500);
  }

  private retryMessage(messageId: number): void {
    if (this.chatId === 0) {
      return;
    }
    MessageStore.getInstance().retrySend(this.chatId, messageId);
  }

  /** 选择图片并发送 */
  private async selectPhoto(): Promise<void> {
    try {
      const photoPicker = new picker.PhotoViewPicker();
      const photoSelectOptions = new picker.PhotoSelectOptions();
      photoSelectOptions.MIMEType = picker.PhotoViewMIMETypes.IMAGE_TYPE;
      photoSelectOptions.maxSelectNumber = 10;
      const selectResult: picker.PhotoSelectResult = await photoPicker.select(photoSelectOptions);
      // PhotoSelectResult.photoUris is string[]
      const uris: Array<string> = selectResult?.photoUris ?? [];
      if (uris.length > 0 && this.chatId !== 0) {
        // 转换 file:// URI 为绝对路径（TDLib inputFileLocal 需要真实路径）
        const paths: Array<string> = [];
        for (const uri of uris) {
          const path: string = this.uriToPath(uri);
          if (path.length > 0) {
            paths.push(path);
          }
        }
        if (paths.length === 0) {
          return;
        }
        if (paths.length === 1) {
          hilog.info(0x0012, 'ChatPanel', 'selectPhoto: single=%{private}s', paths[0]);
          MessageStore.getInstance().sendPhoto(this.chatId, paths[0]);
          return;
        }
        // F08：多选即相册（sendMessageAlbum → 同 media_album_id 多条消息）
        hilog.info(0x0012, 'ChatPanel', 'selectPhoto: album count=%{public}d', paths.length);
        MessageStore.getInstance().sendPhotoAlbum(this.chatId, paths).catch((err: Error): void => {
          this.showToast(`相册发送失败：${err.message}`);
        });
      }
    } catch (err) {
      hilog.error(0x0012, 'ChatPanel', 'selectPhoto failed: %{public}s', JSON.stringify(err));
    }
  }

  /** 选择文件并发送 */
  private async selectDocument(): Promise<void> {
    try {
      const documentPicker = new picker.DocumentViewPicker();
      const documentSelectOptions = new picker.DocumentSelectOptions();
      documentSelectOptions.maxSelectNumber = 1;
      documentSelectOptions.defaultFilePathUri = 'internal://cache/';
      const uris: Array<string> = await documentPicker.select(documentSelectOptions);
      if (uris && uris.length > 0 && this.chatId !== 0) {
        const fileUri: string = uris[0];
        const filePath: string = this.uriToPath(fileUri);
        let fileName: string = filePath.split('/').pop() || '文件';
        hilog.info(0x0012, 'ChatPanel', 'selectDocument: uri=%{private}s path=%{private}s', fileUri, filePath);
        MessageStore.getInstance().sendDocument(this.chatId, filePath, fileName);
      }
    } catch (err) {
      hilog.error(0x0012, 'ChatPanel', 'selectDocument failed: %{public}s', JSON.stringify(err));
    }
  }

  /**
   * 将 HarmonyOS file:// URI 转换为 TDLib 可用的绝对路径。
   * picker 返回的 URI 格式：file://media/Photo/... 或 file:///data/storage/...
   * 使用 fileUri.FileUri(uri).path 解析真实文件系统路径
   */
  private uriToPath(uri: string): string {
    if (!uri) {
      return '';
    }
    try {
      // 使用 HarmonyOS FileUri API 解析真实路径
      const uriObj: fileUri.FileUri = new fileUri.FileUri(uri);
      const realPath: string = uriObj.path;
      hilog.info(0x0012, 'ChatPanel', 'uriToPath: %{private}s -> %{private}s', uri, realPath);
      return realPath;
    } catch (e) {
      hilog.error(0x0012, 'ChatPanel', 'uriToPath failed: %{public}s', JSON.stringify(e));
      // 降级处理：移除 file:// 前缀
      let path: string = uri;
      if (path.startsWith('file://')) {
        path = path.substring(7);
      }
      return path;
    }
  }

  /** 仓库通知/换会话后的视图重建：分组头合并 + 滚动定位（首屏到底/新消息跟底/上翻锚定） */
  private rebuild(): void {
    const store: MessageStore = MessageStore.getInstance();
    const messages: Array<Record<string, Object>> = store.getMessages(this.chatId);
    const previous: Array<ChatEntryModel> = this.entries;
    const previousLastKey: string = previous.length > 0 ? previous[previous.length - 1].key : '';

    const entries: Array<ChatEntryModel> = new Array<ChatEntryModel>();
    let lastDayKey: number = -1;
    // 消息分组（UI 打磨）：同 senderKey + 间隔 <10min 为同组（时间去冗余/组合圆角/组尾头像）。
    // 分组标志先行两两计算（含日期边界裁剪），再生成 entries——保证 keySuffix 含最终分组态
    const bubbles: Array<MessageBubbleModel> = new Array<MessageBubbleModel>();
    for (const message of messages) {
      bubbles.push(this.buildBubble(message));
    }
    // 未读分隔线（M7-E）：会话有未读且窗口内存在 id > 已读游标的正数消息 → 首条前插分隔条
    const chat: Record<string, Object> | undefined = ChatListStore.getInstance().getChat(this.chatId);
    const lastReadInbox: number = chat === undefined ? 0 : TdJson.readNumber(chat, TdField.LAST_READ_INBOX_MESSAGE_ID);
    const unreadCount: number = ChatListStore.getInstance().getUnreadCount(this.chatId);
    this.showUnreadDivider = false;
    let dividerInserted = false;
    if (unreadCount > 0 && lastReadInbox > 0) {
      for (const bubble of bubbles) {
        if (bubble.messageId > lastReadInbox) {
          this.showUnreadDivider = true;
          break;
        }
      }
    }
    const dayKeys: Array<number> = new Array<number>();
    for (const bubble of bubbles) {
      dayKeys.push(bubble.dayKey);
    }
    for (let i: number = 0; i < bubbles.length; i++) {
      const bubble: MessageBubbleModel = bubbles[i];
      const prev: MessageBubbleModel | null = i > 0 ? bubbles[i - 1] : null;
      const next: MessageBubbleModel | null = i < bubbles.length - 1 ? bubbles[i + 1] : null;
      // 占位/失败消息不参与分组（乐观发送中途态不污染分组边界）
      const selfStable: boolean = bubble.messageId < 0 || bubble.sendState === BubbleSendState.FAILED;
      const prevStable: boolean = prev !== null &&
        (prev.messageId < 0 || prev.sendState === BubbleSendState.FAILED);
      const nextStable: boolean = next !== null &&
        (next.messageId < 0 || next.sendState === BubbleSendState.FAILED);
      const prevSameDay: boolean = prev !== null && dayKeys[i - 1] === dayKeys[i];
      const nextSameDay: boolean = next !== null && dayKeys[i + 1] === dayKeys[i];
      bubble.groupedWithPrev = !selfStable && !prevStable && sameGroupable(prev, bubble) && prevSameDay;
      bubble.groupedWithNext = !selfStable && !nextStable && sameGroupable(bubble, next) && nextSameDay;
    }
    // F08：相册聚合——同 albumId 的连续成员归入首条（官方为一组一个气泡 + 一条时间）
    const albumFirstIndex: Map<string, number> = new Map<string, number>();
    const albumHidden: Set<number> = new Set<number>();
    for (let k: number = 0; k < bubbles.length; k++) {
      const member: MessageBubbleModel = bubbles[k];
      if (member.albumId.length === 0) {
        continue;
      }
      const firstIndex: number | undefined = albumFirstIndex.get(member.albumId);
      if (firstIndex === undefined) {
        albumFirstIndex.set(member.albumId, k);
      } else {
        albumHidden.add(k);
      }
    }
    const albumIds: Array<string> = Array.from(albumFirstIndex.keys());
    for (const albumId of albumIds) {
      const firstIndexObj: number | undefined = albumFirstIndex.get(albumId);
      if (firstIndexObj === undefined) {
        continue;
      }
      const firstIndex: number = firstIndexObj;
      const first: MessageBubbleModel = bubbles[firstIndex];
      const items: Array<AlbumItem> = [];
      for (let k: number = firstIndex; k < bubbles.length; k++) {
        const member: MessageBubbleModel = bubbles[k];
        if (member.albumId !== albumId) {
          continue;
        }
        if (member.photoFileId !== 0 || member.videoFileId !== 0) {
          items.push(AlbumItem.of(member));
        }
      }
      if (items.length > 1) {
        first.albumItems = items;
        // 相册内其它成员不显示（首条代表整组；时间/菜单挂首条）
        const store: FileDownloadStore = FileDownloadStore.getInstance();
        for (let idx: number = 0; idx < items.length; idx++) {
          const fileId: number = items[idx].fileId;
          if (fileId !== 0 && !store.isReady(fileId) && !store.isFailed(fileId)) {
            store.downloadFile(fileId, DownloadPriority.THUMBNAIL, 0, 0);
          }
        }
      }
    }
    for (let i: number = 0; i < bubbles.length; i++) {
      const bubble: MessageBubbleModel = bubbles[i];
      if (albumHidden.has(i)) {
        continue;
      }
      if (bubble.dayKey !== lastDayKey) {
        const header: ChatEntryModel = new ChatEntryModel();
        header.isHeader = true;
        header.key = `d${bubble.dayKey}`;
        header.headerText = TimeFormat.formatDayLabel(bubble.dateSeconds, Date.now());
        entries.push(header);
        lastDayKey = bubble.dayKey;
      }
      // 未读分隔条（M7-E）：首条未读正数消息前插入（一次性）
      if (this.showUnreadDivider && !dividerInserted && bubble.messageId > lastReadInbox) {
        const divider: ChatEntryModel = new ChatEntryModel();
        divider.isDivider = true;
        divider.key = 'unreadDivider';
        entries.push(divider);
        dividerInserted = true;
      }
      const item: ChatEntryModel = new ChatEntryModel();
      // 多选标志（M7-D3）：回填进模型（keySuffix 含 selected/selectionMode，勾选变化驱动重建）
      bubble.selectionMode = this.selectionMode;
      bubble.selected = this.selectionMode && this.selectedIds.includes(bubble.messageId);
      item.key = `m${bubble.keySuffix()}`;
      item.bubble = bubble;
      entries.push(item);
    }
    this.entries = entries;
    this.loadingOlder = store.isLoadingOlder(this.chatId);
    this.allLoaded = !store.canLoadOlder(this.chatId) && !this.loadingOlder;
    this.firstPageReady = store.hasCache(this.chatId);
    this.firstPagePending = store.isFirstPagePending(this.chatId);
    store.markViewedUpToLatest(this.chatId);

    if (entries.length === 0) {
      this.positioned = false;
      return;
    }
    if (!this.positioned) {
      this.positioned = true;
      this.scrollAfterRender(entries.length - 1, ScrollAlign.END);
      return;
    }
    const lastKey: string = entries[entries.length - 1].key;
    if (lastKey !== previousLastKey) {
      // 底部有新消息（收/发）：stackFromEnd 自动维持视口，此处兜底跟底
      this.scrollAfterRender(entries.length - 1, ScrollAlign.END);
    }
    // 头部插入（上翻页到达）的视口稳定由 stackFromEnd 接管，不再手工锚定补偿

    // 跳转补跳（M6-2）：loadAroundMessage 上下文到达后定位 pendingJumpId 目标
    if (this.pendingJumpId !== 0) {
      const index: number = this.indexOfMessage(this.pendingJumpId);
      if (index >= 0) {
        const target: number = this.pendingJumpId;
        this.pendingJumpId = 0;
        this.scrollAfterRender(index, ScrollAlign.CENTER);
        this.flashHighlight(target);
      }
    }
  }

  /** 滚动定位须在 @State 渲染提交后执行（同步调用会被旧布局吞掉/钳制），延迟到下一宏任务 */
  private scrollAfterRender(index: number, align: ScrollAlign): void {
    setTimeout((): void => {
      this.scroller.scrollToIndex(index, false, align);
    }, 0);
  }

  /** TDLib message → 气泡视图模型（原对象不变更，纯投影；媒体分支经 MessageContent 提取） */
  private buildBubble(message: Record<string, Object>): MessageBubbleModel {
    const store: MessageStore = MessageStore.getInstance();
    const bubble: MessageBubbleModel = new MessageBubbleModel();
    bubble.messageId = TdJson.readNumber(message, TdField.ID);
    bubble.chatId = this.chatId;
    bubble.isOutgoing = message[TdField.IS_OUTGOING] === true;
    this.attachSender(bubble, message);
    bubble.dateSeconds = TdJson.readNumber(message, TdField.DATE);
    bubble.timeText = TimeFormat.formatTime(bubble.dateSeconds);
    bubble.dayKey = TimeFormat.dayKeyOf(bubble.dateSeconds);
    bubble.text = ChatPanel.extractText(message);
    // M5 富文本：messageText 的 entities 切片 + 样式指纹（气泡重建键用）
    const content: Record<string, Object> | null = TdJson.asRecord(message[TdField.CONTENT]);
    bubble.segments = ChatPanel.extractSegments(content, TdField.TEXT);
    this.attachMedia(bubble, message);
    // F05：投票投影（mediaKind 恒 NONE；poll 非空时气泡走 pollBubble 分支）
    bubble.poll = MessageContent.pollOf(message);
    // F08：相册分组 id（同 id 的连续消息在 rebuild 阶段合并为一个拼图气泡）
    bubble.albumId = MessageContent.albumIdOf(message);
    // F07：网页链接预览（content.web_page）
    bubble.webPage = MessageContent.webPageOf(message);
    // F06：位置/联系人投影
    bubble.location = MessageContent.locationOf(message);
    bubble.contact = MessageContent.contactOf(message);
    this.attachReplyInfo(bubble, message);
    // M6-3：已编辑标记（edit_date）与转发来源标签（forward_info.origin）
    bubble.edited = TdJson.readNumber(message, TdField.EDIT_DATE) > 0;
    bubble.forwarded = MessageContent.isForwarded(message);
    bubble.forwardFrom = MessageContent.forwardFromNameOf(message);
    // M7-D1：reactions 投影（interaction_info.reactions.messageReactions.reactions，
    // 仅 reactionTypeEmoji 类型；customEmoji v1 跳过）
    ChatPanel.attachReactions(bubble, message);
    // F23：编辑可用性以服务端 can_be_edited 为准；未缓存时先用 48h 估算并异步补查
    const canEdit: boolean | null = MessageStore.getInstance().canEditOf(this.chatId, bubble.messageId);
    bubble.editState = canEdit === null ? 0 : (canEdit ? 1 : 2);
    if (canEdit === null && bubble.isOutgoing && bubble.messageId > 0) {
      MessageStore.getInstance().fetchCanEdit(this.chatId, bubble.messageId);
    }
    // 服务消息（F28）：居中提示条，跳过媒体/文本投影
    bubble.serviceText = MessageContent.serviceTextOf(message);
    // 内联键盘（F12）：仅已确认的消息（本地占位 id ≤ 0 时 markup 尚未落库）
    if (bubble.messageId > 0) {
      bubble.botKeyboard = InlineKeyboardModel.of(message);
    }
    bubble.highlighted = this.highlightMessageId !== 0 && bubble.messageId === this.highlightMessageId;
    bubble.styleKey = `${RichText.fingerprint(bubble.segments)}_${RichText.fingerprint(bubble.captionSegments)}`;
    const state: Record<string, Object> | null = TdJson.asRecord(message[TdField.SENDING_STATE]);
    if (state !== null) {
      const type: Object | undefined = state[TdField.TYPE];
      if (type === TdSendingState.PENDING) {
        bubble.sendState = BubbleSendState.SENDING;
      } else if (type === TdSendingState.FAILED) {
        bubble.sendState = BubbleSendState.FAILED;
        bubble.canRetry = state[TdField.CAN_RETRY] !== false;
        const error: Record<string, Object> | null = TdJson.asRecord(state[TdField.ERROR]);
        if (error !== null) {
          const msg: Object | undefined = error[TdField.MESSAGE];
          if (typeof msg === 'string') {
            bubble.errorText = msg;
          }
        }
      }
    } else if (bubble.isOutgoing && bubble.messageId > 0) {
      // 无 sending_state 且为已确认的正数 id 消息 = 已送出；已读双勾由 outbox 游标判定
      bubble.sendState = BubbleSendState.SENT;
      bubble.isRead = store.isOutgoingRead(this.chatId, bubble.messageId);
    }
    return bubble;
  }

  /**
   * 媒体投影：content → mediaKind + 展示字段（photo 选中档 / video 封面 / document 文件信息 /
   * 语音·动图·贴纸占位）。同时把 content 携带的 file 对象种入 FileDownloadStore
   * （TDLib 自动下载进行中 / 历史缓存已完成的场景，后续 updateFile 无缝接续）。
   * 提取失败（缺 file/尺寸）一律降级为占位文案——占位不崩溃。
   */
  private attachMedia(bubble: MessageBubbleModel, message: Record<string, Object>): void {
    const content: Record<string, Object> | null = TdJson.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return;
    }
    const kind: string = MessageContent.mediaKindOf(content);
    if (kind === MediaKind.NONE) {
      // messageUnsupported（含发送失败被降级的媒体）：保留占位气泡形态，
      // 至少让用户看到"这里有过一条媒体"而不是退化成文本兜底
      if (MessageContent.isUnsupported(content)) {
        bubble.mediaPlaceholder = true;
        bubble.placeholder = '[不支持的消息]';
      }
      return; // 文本/未知：原路径
    }
    // 投影失败的媒体（文件 id 为 0，多见于发送失败/未上传完成）保留媒体形态：
    // 由下方各分支置 placeholder + 失败标记，末尾统一打上 mediaPlaceholder
    const noteLike: boolean = MessageContent.isVideoNote(content);
    const files: FileDownloadStore = FileDownloadStore.getInstance();
    bubble.caption = MessageContent.extractCaption(content);
    // M5 富文本：媒体 caption 同为 formattedText（含 entities），切片供气泡渲染
    bubble.captionSegments = ChatPanel.extractSegments(content, TdField.CAPTION);
    if (kind === MediaKind.PHOTO) {
      const photo: PhotoInfo | null = MessageContent.extractPhoto(content);
      if (photo !== null && photo.selected !== null) {
        bubble.mediaKind = kind;
        bubble.photoFileId = photo.selected.fileId;
        bubble.photoWidth = photo.selected.width;
        bubble.photoHeight = photo.selected.height;
        bubble.photoMini = photo.miniData.length > 0 ? `data:image/jpeg;base64,${photo.miniData}` : '';
        files.trackFile(photo.selected.file);
      } else if (photo !== null && photo.miniData.length > 0) {
        // 无 sizes 只有 minithumbnail（M3-media 复审修复）：mini 先行灰底显示（无下载目标可拉）
        bubble.mediaKind = kind;
        bubble.photoMini = `data:image/jpeg;base64,${photo.miniData}`;
      } else {
        bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, '');
      }
    } else if (kind === MediaKind.VIDEO) {
      // F09：圆形视频（video_note）单独建模，渲染走圆形气泡
      if (MessageContent.isVideoNote(content)) {
        const note: VideoNoteModel | null = VideoNoteModel.of(content);
        if (note !== null) {
          bubble.mediaKind = kind;
          bubble.videoNote = note;
        } else {
          bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, '');
        }
      }
      const video: VideoInfo | null = MessageContent.extractVideo(content);
      if (video !== null) {
        bubble.mediaKind = kind;
        if (bubble.videoNote === null) {
        bubble.videoFileId = video.fileId;
        bubble.videoFileName = video.fileName;
        bubble.videoDurationText = MessageContent.formatDuration(video.durationSeconds);
        bubble.videoThumbFileId = video.thumbFileId;
        bubble.videoThumbWidth = video.thumbWidth;
        bubble.videoThumbHeight = video.thumbHeight;
        // 本体宽高透传：无 thumbnail 时气泡按视频原生比例估高（复审修复）
        bubble.videoWidth = video.width;
        bubble.videoHeight = video.height;
        bubble.videoMini = video.miniData.length > 0 ? `data:image/jpeg;base64,${video.miniData}` : '';
        }
        files.trackFile(video.videoFile);
        files.trackFile(video.thumbFile);
      } else {
        bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, '');
      }
    } else if (kind === MediaKind.DOCUMENT) {
      const doc: DocumentInfo | null = MessageContent.extractDocument(content);
      if (doc !== null) {
        bubble.mediaKind = kind;
        bubble.docFileId = doc.fileId;
        bubble.docFileName = doc.fileName;
        bubble.docSizeText = MessageContent.formatBytes(doc.sizeBytes);
        files.trackFile(doc.docFile);
      } else {
        bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, '');
      }
    } else if (kind === MediaKind.VOICE) {
      const voice: VoiceInfo | null = MessageContent.extractVoice(content);
      const duration: string = voice === null ? '' : MessageContent.formatDuration(voice.durationSeconds);
      bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, duration);
      if (voice !== null && voice.voiceFileId !== 0) {
        bubble.mediaKind = kind;
        bubble.audioFileId = voice.voiceFileId;
        bubble.voiceWaveform = voice.waveform;
        bubble.voiceUnheard = !voice.isListened;
        bubble.audioDurationText = duration;
        bubble.voiceTranscriptState = voice.transcriptState;
        bubble.voiceTranscript = voice.transcript;
        files.trackFile(voice.voiceFile);
      }
    } else if (kind === MediaKind.AUDIO) {
      const audio: AudioInfo | null = MessageContent.extractAudio(content);
      const duration: string = audio === null ? '' : MessageContent.formatDuration(audio.durationSeconds);
      bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, duration);
      if (audio !== null && audio.audioFileId !== 0) {
        bubble.mediaKind = kind;
        bubble.audioFileId = audio.audioFileId;
        bubble.audioDurationText = duration;
        const title: string = audio.title.length > 0 ? audio.title : audio.fileName;
        bubble.audioTitle = audio.performer.length > 0 ? `${title} - ${audio.performer}` : title;
        files.trackFile(audio.audioFile);
      }
    } else if (kind === MediaKind.ANIMATION) {
      const anim: AnimationInfo | null = MessageContent.extractAnimation(content);
      bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, '');
      if (anim !== null && anim.animFileId !== 0) {
        bubble.mediaKind = kind;
        bubble.animFileId = anim.animFileId;
        bubble.animThumbFileId = anim.thumbFileId;
        bubble.animMini = anim.miniData;
        bubble.animIsGif = anim.mimeType === 'image/gif';
        bubble.animWidth = anim.width;
        bubble.animHeight = anim.height;
        bubble.animFileName = anim.fileName;
        files.trackFile(anim.animFile);
        files.trackFile(anim.thumbFile);
      }
    } else if (kind === MediaKind.STICKER) {
      const sticker: StickerInfo | null = MessageContent.extractSticker(content);
      bubble.placeholder = MessageContent.mediaPlaceholderOf(kind, sticker === null ? '' : sticker.emoji);
      if (sticker !== null && (sticker.stickerFileId !== 0 || sticker.thumbFileId !== 0)) {
        bubble.mediaKind = kind;
        bubble.stickerFormat = sticker.formatType;
        bubble.stickerEmoji = sticker.emoji;
        bubble.stickerFileId = sticker.stickerFileId;
        bubble.stickerThumbFileId = sticker.thumbFileId;
        bubble.stickerWidth = sticker.width;
        bubble.stickerHeight = sticker.height;
        files.trackFile(sticker.stickerFile);
        files.trackFile(sticker.thumbFile);
      }
    }
    // 兜底：路过了媒体分支但模型没建起来（file id 0 / 缺尺寸）→ 媒体占位气泡
    if (bubble.mediaKind === MediaKind.NONE && bubble.placeholder.length > 0) {
      bubble.mediaKind = kind;
      bubble.mediaPlaceholder = true;
      bubble.mediaPlaceholderCircle = noteLike;
    }
  }

  /**
   * 回复引用投影（M6-2）：
   * - 同会话回复（主场景）：origin/content 恒 null——摘要与名称从本地缓存查源消息，
   *   未命中异步 fetchMessage 补拉（到达后 notifyChanged → rebuild 刷新引用条）；
   * - 跨会话回复：origin（hiddenUser 名 / channel 标题）+ content 预览。
   */
  private attachReplyInfo(bubble: MessageBubbleModel, message: Record<string, Object>): void {
    const ref: ReplyRef | null = MessageContent.replyRefOf(message);
    if (ref === null) {
      return;
    }
    bubble.replyToMessageId = ref.messageId;
    bubble.replyToChatId = ref.chatId;
    if (ref.chatId === this.chatId) {
      const src: Record<string, Object> | null =
        MessageStore.getInstance().getMessageById(this.chatId, ref.messageId);
      if (src !== null) {
        bubble.replyToName = src[TdField.IS_OUTGOING] === true ? '你' : this.chatTitleFallback();
        bubble.replyToPreview = MessageContent.previewTextOf(src);
      } else {
        bubble.replyToName = this.chatTitleFallback();
        bubble.replyToPreview = '';
        MessageStore.getInstance().fetchMessage(this.chatId, ref.messageId);
      }
    } else {
      bubble.replyToName = MessageContent.originNameOf(ref.origin, this.chatTitleFallback());
      bubble.replyToPreview = MessageContent.previewOfContent(ref.content);
    }
  }

  /** reactions 投影（M7-D1）：emoji/计数/chosen 三并排数组 + 自己已选 emoji */
  private static attachReactions(bubble: MessageBubbleModel, message: Record<string, Object>): void {
    const info: Record<string, Object> | null = TdJson.asRecord(message[TdField.INTERACTION_INFO]);
    if (info === null) {
      return;
    }
    const wrapper: Record<string, Object> | null = TdJson.asRecord(info[TdField.REACTIONS]);
    if (wrapper === null) {
      return;
    }
    const listObj: Object | undefined = wrapper[TdField.REACTIONS];
    if (!Array.isArray(listObj)) {
      return;
    }
    const list: Array<Object> = listObj as Array<Object>;
    const emojis: Array<string> = new Array<string>();
    const counts: Array<number> = new Array<number>();
    const chosen: Array<boolean> = new Array<boolean>();
    let myChosen: string = '';
    for (const item of list) {
      const reaction: Record<string, Object> | null = TdJson.asRecord(item);
      if (reaction === null) {
        continue;
      }
      const type: Record<string, Object> | null = TdJson.asRecord(reaction[TdField.REACTION_TYPE]);
      if (type === null || type['@type'] !== TdType.REACTION_TYPE_EMOJI) {
        continue; // customEmoji v1 跳过
      }
      const emojiObj: Object | undefined = type[TdField.EMOJI];
      const emoji: string = typeof emojiObj === 'string' ? emojiObj : '';
      if (emoji.length === 0) {
        continue;
      }
      emojis.push(emoji);
      counts.push(TdJson.readNumber(reaction, TdField.TOTAL_COUNT));
      const isChosen: boolean = reaction[TdField.IS_CHOSEN] === true;
      chosen.push(isChosen);
      if (isChosen) {
        myChosen = emoji;
      }
    }
    bubble.reactionEmojis = emojis;
    bubble.reactionCounts = counts;
    bubble.reactionChosen = chosen;
    bubble.myChosenEmoji = myChosen;
  }

  /** 会话对方名兜底：标题（私聊即对方名/群名）；空则「成员」 */
  private chatTitleFallback(): string {
    const title: string = ChatListStore.getInstance().getTitle(this.chatId);
    return title.length > 0 ? title : '成员';
  }

  /**
   * 发送者投影（UI 打磨）：
   * - senderKey 分组键：outgoing='me'；私聊 incoming='peer'；群聊=messageSenderUser.user_id /
   *   messageSenderChat.chat_id 字符串（匿名群管理员以 chat 发送者出现）；
   * - 私聊 incoming：头像用会话头像（chatAvatarFileId 三级渲染）；
   * - 群聊 incoming：昵称 = UserStore.displayName（user_id 异步 ensureUser，到达后重建刷新），
   *   着色/首字母按 user_id hash；精确头像挂 M7 用户头像体系；
   * - outgoing：无头像无昵称（右侧自分）。
   */
  private attachSender(bubble: MessageBubbleModel, message: Record<string, Object>): void {
    if (bubble.isOutgoing) {
      bubble.senderKey = 'me';
      return;
    }
    const isPrivate: boolean = ChatListStore.getInstance().isPrivateChat(this.chatId);
    if (isPrivate) {
      bubble.senderKey = 'peer';
      bubble.chatAvatarFileId = ChatListStore.getInstance().getAvatarFileId(this.chatId);
      bubble.chatAvatarMini = ChatListStore.getInstance().getAvatarMini(this.chatId);
      // 头像下载触发（PR21 审计 P1-1）：列表页 ChatAvatar 已下载过的直接复用全局就绪态；
      // 未渲染过的会话由此处兜底触发，下载完成经 UserStore→rebuild 链外的 FileDownloadStore
      // 全局状态在下次 rebuild（新消息/切会话）取到——聊天页头像首帧 mini 先行可接受
      const files: FileDownloadStore = FileDownloadStore.getInstance();
      if (bubble.chatAvatarFileId !== 0 && !files.isReady(bubble.chatAvatarFileId) &&
        !files.isFailed(bubble.chatAvatarFileId)) {
        files.downloadFile(bubble.chatAvatarFileId, DownloadPriority.THUMBNAIL, 0, 0);
      }
      return;
    }
    // 群聊：sender_id 解析
    const sender: Record<string, Object> | null = TdJson.asRecord(message[TdField.SENDER_ID]);
    let senderId: number = 0;
    let isUserSender: boolean = true;
    if (sender !== null) {
      const typeObj: Object | undefined = sender[TdField.TYPE];
      if (typeObj === TdType.MESSAGE_SENDER_USER) {
        senderId = TdJson.readNumber(sender, TdField.USER_ID);
      } else if (typeObj === TdType.MESSAGE_SENDER_CHAT) {
        senderId = TdJson.readNumber(sender, TdField.CHAT_ID);
        isUserSender = false;
      }
    }
    bubble.senderKey = senderId !== 0 ? `s${senderId}` : 'peer';
    let name: string = '';
    if (senderId !== 0) {
      if (isUserSender) {
        name = UserStore.getInstance().displayName(senderId);
        if (name.length === 0) {
          UserStore.getInstance().ensureUser(senderId);
        }
      } else {
        name = ChatListStore.getInstance().getTitle(senderId);
      }
    }
    bubble.senderName = name.length > 0 ? name : '成员';
    bubble.senderColor = ChatUi.peerNameColor(senderId !== 0 ? senderId : this.chatId); // 官方 NameFg 色板
    bubble.senderLetter = ChatUi.avatarLetter(bubble.senderName);
  }


  /** messageText 纯文本提取（content.text.text；视图渲染用切片见 extractSegments） */
  private static extractText(message: Record<string, Object>): string {
    const content: Record<string, Object> | null = TdJson.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return '';
    }
    const type: Object | undefined = content[TdField.TYPE];
    if (type !== TdMessageContent.TEXT) {
      return '';
    }
    const formatted: Record<string, Object> | null = TdJson.asRecord(content[TdField.TEXT]);
    if (formatted === null) {
      return '';
    }
    const text: Object | undefined = formatted[TdField.TEXT];
    return typeof text === 'string' ? text : '';
  }

  /**
   * formattedText 富文本切片提取（M5）：
   * content[field]（messageText 的 text / 媒体的 caption）→ RichText.parse 切片序列；
   * 非文本类型 / 缺字段 / 空文本返回空数组（气泡走纯 Text 路径）。
   */
  private static extractSegments(content: Record<string, Object> | null,
    field: string): Array<RichSegment> {
    if (content === null) {
      return [];
    }
    const formatted: Record<string, Object> | null = TdJson.asRecord(content[field]);
    if (formatted === null) {
      return [];
    }
    return RichText.parse(formatted);
  }

}
