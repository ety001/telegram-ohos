/**
 * 消息气泡（M3 / M3-media / M5 富文本）：ChatPanel 消息流子组件。
 *
 * 分支结构（model.mediaKind）：
 * - photo：选中档（宽 ≤1080）下载完成前 minithumbnail（base64 data URI）立即显示，完成后换真图；
 *   无边框纯图 + 底部时间覆盖层；点击全屏预览（ChatPanel overlay）
 * - video：thumbnail（minithumbnail 先行）+ 播放按钮覆盖；点击触发下载（高优先），
 *   完成后自动拉起 AVPlayer 播放页
 * - document：文件名/大小 + 下载按钮；点击下载，完成自动走 DocumentViewPicker 保存到用户目录
 * - voice/animation/sticker/audio：占位文案（M5 实装），**占位不崩溃**
 * - 文本（默认）：formattedText 富文本渲染（M5）——entities 切分（RichText，UTF-16 code unit
 *   与 JS 字符串同基）→ Text 子 Span 样式（bold/italic/underline/strikethrough/code/链接色）；
 *   Url/TextUrl 切片可点击（stopPropagation 防误触气泡动作，openLink 拉起浏览器/深链）
 *
 * 下载状态：组件订阅 FileDownloadStore（onFileChanged → 本地 @State），
 * ForEach 键不含下载进度（避免整泡重建），气泡内部自刷新。
 *
 * 状态角标：发送中时钟 / 失败红色感叹号（点击重试）/ 已送出单勾 / 已读双勾。
 */
import { common } from '@kit.AbilityKit';
import { menuIconModifier } from './MenuIcons';
import { pasteboard } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TgsStickerView } from './TgsStickerView';
import { CustomEmojiStore } from '../core/CustomEmojiStore';
import { PollView } from './PollView';
import { PollModel } from '../core/PollModel';
import { LocationModel, ContactModel } from '../core/PlaceModel';
import { StaticMapProvider } from '../core/StaticMapProvider';
import { WebPageModel } from '../core/WebPageModel';
import { AlbumItem, AlbumCell, albumCells } from '../core/AlbumModel';
import { VideoNoteModel } from '../core/VideoNoteModel';
import { InlineKeyboardModel, BotButton } from '../core/InlineKeyboardModel';
import {ChatUi, ChatMetrics } from '../pages/ChatUi';
import { ChatAvatar } from './ChatAvatar';
import { MediaKind } from '../core/MessageContent';
import { RichSegment } from '../core/RichText';
import { FileDownloadStore, DownloadPriority } from '../core/FileDownloadStore';
import { MediaSaver, SaveResult } from '../core/MediaSaver';
import { AudioPlayerController, AudioSnapshot, AudioState } from '../core/AudioPlayerController';
import { MessageStore } from '../core/MessageStore';
import { TdType } from '../core/TdConstants';
import { PlayIcon, PauseIcon } from './Icons';
/** 气泡尾巴是否绘制（F25：已用 rawfile SVG + overlay 方案落地，见 tailOverlay）。
 *  尾巴不画时不能把尾侧底角归零，否则自己发的消息右下角是直角、像被切掉。 */
const TAIL_RENDERED: boolean = true;
/** 气泡尺寸统一取自 ChatMetrics（官方 msgMaxWidth 430 / 内边距后 408） */
const TEXT_MAX_WIDTH: number = ChatMetrics.MSG_TEXT_MAX_WIDTH;
const MSG_MAX_WIDTH: number = ChatMetrics.MSG_MAX_WIDTH;
const TAG: string = 'MessageBubble';
/** 网页预览卡片尺寸（官方受 msgMaxWidth 430 约束，这里取 280 的紧凑卡片宽） */
const WEB_CARD_WIDTH: number = 280;
const WEB_CARD_BIG_HEIGHT: number = 140;
/** 小图模式缩略图边长（官方 pw = max(_pixw, lineHeight) 约 80） */
const WEB_CARD_THUMB: number = 80;
/** 圆形视频直径（官方 length 档约 200dp；定值避免百分比在未定宽气泡里塌陷） */
const NOTE_SIZE: number = 190;
/** 相册拼图容器（官方按内容比例，这里固定 300×300 上限内） */
const ALBUM_WIDTH: number = 300;
const ALBUM_HEIGHT: number = 300;


/** 媒体气泡展示尺寸（vp） */
const MEDIA_WIDTH: number = 240;
const MEDIA_MAX_HEIGHT: number = 320;
const DEFAULT_ASPECT: number = 4 / 3;
/** 消息编辑窗口（Telegram 文本消息 48h；超出服务端必拒，菜单项直接隐藏） */
const EDIT_WINDOW_SECONDS: number = 48 * 3600;

/** 文档气泡动作态（docState） */
class DocActionState {
  static readonly IDLE: string = 'idle';
  static readonly DOWNLOADING: string = 'downloading';
  static readonly READY: string = 'ready';
  static readonly SAVING: string = 'saving';
  static readonly SAVED: string = 'saved';
  static readonly FAILED: string = 'failed';
}

/** 气泡视图模型：由 TDLib message 对象按需投影（ChatPanel 构建） */
export class MessageBubbleModel {
  messageId: number = 0;
  isOutgoing: boolean = false;
  /** F13 语音转写：'none' | 'pending' | 'text' | 'error' + 文本（pending 时是部分结果） */
  voiceTranscriptState: string = 'none';
  voiceTranscript: string = '';
  /**
   * F23 编辑可用性三态：0 = 未知（用 48h 兜底估算）/ 1 = 服务端允许 / 2 = 服务端不允许。
   * 由 ChatPanel 用 `MessageStore.canEditOf()` 填充，未知时异步补查。
   */
  editState: number = 0;
  text: string = '';
  /** M5 富文本：messageText 的 entities 样式切片（空 = 纯文本走原 Text 路径） */
  segments: Array<RichSegment> = [];
  /** photo/video/document 的 caption 样式切片（同上） */
  captionSegments: Array<RichSegment> = [];
  /** 富文本样式指纹（keySuffix 用：仅改 entity 不改文本的编辑也能触发重建） */
  styleKey: string = '';
  timeText: string = '';
  /** 发送时间（unix 秒，分组头计算用） */
  dateSeconds: number = 0;
  /** sending / failed / sent（sent = 已送出服务器；isRead 另计） */
  sendState: string = 'none';
  isRead: boolean = false;
  /** 失败原因（TDLib error.message 或本地超时文案，气泡下方小字透传） */
  errorText: string = '';
  canRetry: boolean = false;
  /** 分组头 day key（由 ChatPanel 生成分组头，气泡内不渲染） */
  dayKey: number = 0;

  // ---------------- 媒体（M3-media） ----------------
  /** 媒体分支（MediaKind.*；none = 文本/占位走原路径） */
  mediaKind: string = MediaKind.NONE;
  /** photo：minithumbnail data URI（无则空串） */
  photoMini: string = '';
  photoFileId: number = 0;
  photoWidth: number = 0;
  photoHeight: number = 0;
  /** video：封面（minithumbnail data URI）+ thumbnail 文件 + 视频本体 */
  videoMini: string = '';
  videoThumbFileId: number = 0;
  videoThumbWidth: number = 0;
  videoThumbHeight: number = 0;
  /** 视频本体宽高（无 thumbnail 时气泡按原生比例估高） */
  videoWidth: number = 0;
  videoHeight: number = 0;
  videoFileId: number = 0;
  videoFileName: string = '';
  videoDurationText: string = '';
  /** document */
  docFileId: number = 0;
  docFileName: string = '';
  docSizeText: string = '';
  /** photo/video/document 共用 caption（formattedText.text） */
  caption: string = '';
  /** voice/animation/sticker/audio/未知类型占位文案 */
  placeholder: string = '';
  /**
   * 媒体投影失败（文件 id 为 0 / 缺尺寸，典型是发送失败或尚未上传完成）：
   * 仍按媒体形态渲染灰底占位 + 失败标记，**不退化成文本兜底**，
   * 让用户看得出自己发的是什么类型（对齐官方失败态）。
   */
  mediaPlaceholder: boolean = false;
  /** 占位是否按圆形渲染（video_note 投影失败） */
  mediaPlaceholderCircle: boolean = false;
  /** 投票模型（F05；null = 非投票消息） */
  poll: PollModel | null = null;
  /** 圆形视频（F09；null = 非 video_note） */
  videoNote: VideoNoteModel | null = null;
  /** 内联键盘（F12；null = 该消息无内联键盘） */
  botKeyboard: InlineKeyboardModel | null = null;
  /** 服务消息文案（F28；非空 = 居中提示条，不进气泡/头像布局） */
  serviceText: string = '';
  /** 相册分组 id（F08；'' = 非相册消息） */
  albumId: string = '';
  /** 相册成员（>=2 时本条渲染为相册气泡；由 ChatPanel 聚合回填） */
  albumItems: Array<AlbumItem> = [];
  /** 网页链接预览（F07；null = 无预览卡片） */
  webPage: WebPageModel | null = null;
  /** 位置/场地模型（F06；null = 非位置消息） */
  location: LocationModel | null = null;
  /** 联系人模型（F06；null = 非联系人消息） */
  contact: ContactModel | null = null;

  // ---------------- 语音/音频（M6-6） ----------------
  /** 所属会话（openMessageContent 上报用；buildBubble 填充） */
  chatId: number = 0;
  /** 语音：波形 base64（空 = 无波形降级） */
  voiceWaveform: string = '';
  /** 语音：未听蓝点 */
  voiceUnheard: boolean = false;
  /** 语音/音频时长文本（m:ss） */
  audioDurationText: string = '';
  /** 音频：标题（title - performer） */
  audioTitle: string = '';
  /** 语音/音频文件 id（下载+播放目标） */
  audioFileId: number = 0;

  // ---------------- 贴纸与 GIF（M6-7） ----------------
  /** 贴纸格式 @type（stickerFormatWebp 可直渲；tgs/webm 显示静态缩略+动效角标） */
  stickerFormat: string = '';
  stickerEmoji: string = '';
  stickerFileId: number = 0;
  stickerThumbFileId: number = 0;
  /** 贴纸原始尺寸（512 常见；展示 clamp 到 160vp 按比例） */
  stickerWidth: number = 0;
  stickerHeight: number = 0;
  /** GIF/动图本体 file id；animIsGif=true 时下载完成 Image 直渲自动播放 */
  animFileId: number = 0;
  animThumbFileId: number = 0;
  animMini: string = '';
  animIsGif: boolean = false;
  animWidth: number = 0;
  animHeight: number = 0;
  animFileName: string = '';

  // ---------------- 回复引用（M6-2） ----------------
  /** 被回复消息 id（0 = 无引用） */
  replyToMessageId: number = 0;
  /** 被回复消息所在会话（同会话=当前 chatId；跨会话引用显示来源名） */
  replyToChatId: number = 0;
  /** 引用条显示名（「你」/对方名/来源名；异步补拉后重建刷新） */
  replyToName: string = '';
  /** 引用条单行预览 */
  replyToPreview: string = '';
  /** 跳转高亮（M6-2/5：跳转目标短暂强调背景） */
  highlighted: boolean = false;
  // ---------------- 编辑与转发（M6-3） ----------------
  /** 已编辑标记（message.edit_date > 0；时间旁「已编辑」小字） */
  edited: boolean = false;
  /** 转发来源名（message.forward_info.origin；名称不可解析为空串，标签仍显示） */
  forwardFrom: string = '';
  /** 是否转发消息（forward_info 存在；标签渲染门控，与名称可解析性解耦——PR15 审计 P1-2） */
  forwarded: boolean = false;

  // ---------------- 消息分组与发送者（UI 打磨） ----------------
  /** 与前一条同组（同发送者 + <10min）：顶部间距收紧、上侧圆角收小 */
  groupedWithPrev: boolean = false;
  /** 与后一条同组：时间行隐藏（组尾才显示时间+状态） */
  groupedWithNext: boolean = false;
  /** 发送者分组键（'me' / 私聊 'peer' / 群聊 sender id 字符串；分组与头像判定共用） */
  senderKey: string = '';
  /** 群聊发送者昵称（groupStart 且非 outgoing 时渲染；空串不渲染） */
  senderName: string = '';
  /** 群聊发送者着色（uid/标题 hash → 色板，头像底色与昵称同色） */
  senderColor: string = '';
  /** 群聊发送者首字母（字母头像；空串用 #） */
  senderLetter: string = '';
  /** 私聊会话头像 file id（incoming 组尾渲染会话头像；0 无头像） */
  chatAvatarFileId: number = 0;
  chatAvatarMini: string = '';

  // ---------------- reactions（M7-D1） ----------------
  /** emoji reaction 芯片（interaction_info 链投影；customEmoji 类型 v1 不过滤丢弃） */
  reactionEmojis: Array<string> = [];
  reactionCounts: Array<number> = [];
  reactionChosen: Array<boolean> = [];
  /** 自己已选中的 emoji（chip 点击切换/移除判定） */
  myChosenEmoji: string = '';

  // ---------------- 多选（M7-D3；ChatPanel.rebuild 回填，keySuffix 驱动重建） ----------------
  selectionMode: boolean = false;
  selected: boolean = false;

  /** 网页预览指纹（标题/描述/缩略图 file id 任一变化即重建） */
  webPageKey(): string {
    if (this.webPage === null) {
      return 'noweb';
    }
    const page: WebPageModel = this.webPage;
    return `${page.url.length}_${page.title.length}_${page.description.length}_${page.thumbFileId}_${page.bigFileId}`;
  }

  /** 位置/联系人指纹（坐标/场地名/实时位置剩时/联系人名任一变化即重建） */
  placeKey(): string {
    if (this.location !== null) {
      return `loc_${this.location.latitude}_${this.location.longitude}_${this.location.venueTitle}_${this.location.expiresIn}`;
    }
    if (this.contact !== null) {
      return `ct_${this.contact.userId}_${this.contact.phoneNumber}_${this.contact.firstName}`;
    }
    return 'noplace';
  }

  /** 投票指纹（问题/票数/已选/结束态任一变化即重建） */
  pollKey(): string {
    if (this.poll === null) {
      return 'none';
    }
    const poll: PollModel = this.poll;
    let voted: string = '';
    for (let i = 0; i < poll.options.length; i++) {
      voted += poll.options[i].chosen ? '1' : '0';
    }
    return `${poll.pollId}_${poll.totalVoters}_${poll.isClosed}_${voted}_${poll.options.length}`;
  }

  /** ForEach 键后缀：状态/已读/内容指纹任一变化即换键，强制重建气泡（编辑与发送状态机可见刷新） */
  keySuffix(): string {
    // 文本全量入键（M3 复审 MEDIUM 修复：同长度编辑如改错别字时 length 不变会漏刷新）；
    // M5 追加样式指纹：仅改 entity（换链接目标/加粗范围）而文本不变的编辑同样触发重建；
    // M6-2 追加引用字段（补拉源消息后引用条刷新）与高亮态；M6-3 追加已编辑/转发来源
    return `${this.messageId}_${this.sendState}_${this.isRead}_${this.text}_${this.errorText}` +
      `_${this.mediaKind}_${this.photoFileId}_${this.videoFileId}_${this.docFileId}_${this.caption}` +
      `_${this.styleKey}_${this.replyToMessageId}_${this.replyToPreview}_${this.highlighted}` +
      `_${this.edited}_${this.forwardFrom}_${this.voiceUnheard}_${this.stickerFileId}_${this.animFileId}` +
      `_${this.groupedWithPrev}_${this.groupedWithNext}_${this.senderName}_${this.senderColor}` +
      `_${this.reactionEmojis.length}_${this.myChosenEmoji}_${this.reactionCounts.join('/')}` +
      `_${this.selectionMode}_${this.selected}_${this.pollKey()}_${this.placeKey()}_${this.webPageKey()}` +
      `_${this.albumItems.length}_${this.albumItems.length > 0 ? this.albumItems[0].messageId : 0}` +
      `_${this.videoNote !== null ? this.videoNote.fileId : 0}`;
  }
}

/** 发送态枚举值（避免散落字符串） */
export class BubbleSendState {
  static readonly NONE: string = 'none';
  static readonly SENDING: string = 'sending';
  static readonly FAILED: string = 'failed';
  static readonly SENT: string = 'sent';
}

@Component
export struct MessageBubble {
  /** 组件入参（非 private：private 成员无法经组件构造器初始化） */
  model: MessageBubbleModel = new MessageBubbleModel();
  /** 失败气泡点击重试回调（ChatPanel 注入，调 MessageStore.retrySend） */
  onBotButton: (messageId: number, button: BotButton) => void = (messageId: number, button: BotButton): void => {
  };
  onRetry: (messageId: number) => void = (messageId: number): void => {
  };
  /** 图片全屏查看器回调（M7-B1：传消息 id，宿主组装多图清单并定位） */
  onPhotoOpen: (messageId: number) => void = (messageId: number): void => {
  };
  /** 视频播放回调（localPath = TDLib 沙盒绝对路径，播放页 open fd 播放） */
  onVideoOpen: (localPath: string, title: string) => void = (localPath: string, title: string): void => {
  };
  /** 回复动作回调（M6-2：进入回复模式，ChatPanel 挂引用预览条） */
  onReplyAction: (messageId: number) => void = (messageId: number): void => {
  };
  /** 删除动作回调（M6-2：弹删除方式选择，ChatPanel 处理） */
  onDeleteAction: (messageId: number) => void = (messageId: number): void => {
  };
  /** 引用条点击跳转回调（M6-2：滚动定位到被回复消息） */
  onReplyJump: (messageId: number) => void = (messageId: number): void => {
  };
  /** 编辑动作回调（M6-3：进入编辑模式） */
  onEditAction: (messageId: number) => void = (messageId: number): void => {
  };
  /** 转发动作回调（M6-3：打开转发目标选择器） */
  onForwardAction: (messageId: number) => void = (messageId: number): void => {
  };
  /** reaction 选择器回调（M7-D1：宿主弹可用集 ActionMenu） */
  onReactionPicker: (messageId: number) => void = (messageId: number): void => {
  };
  /** 当前会话置顶消息 id（0 无；菜单「置顶/取消置顶」判定，M7-D2；@Prop 随宿主刷新） */
  @Prop chatPinnedId: number = 0;
  /** 置顶切换回调（M7-D2：宿主 pinChatMessage/unpinChatMessage + 重查置顶条） */
  onPinToggle: (messageId: number, pinned: boolean) => void =
    (messageId: number, pinned: boolean): void => {
  };
  /** 会话被 TDLib 判定不可举报（host 缓存该结果后隐藏举报项；当前 schema 无 chat.can_be_reported） */
  @Prop chatReportBlocked: boolean = false;
  /** 举报回调（reportChat 流程在宿主：原因列表/说明补填需弹层） */
  onReportAction: (messageId: number) => void = (messageId: number): void => {
  };
  /** 翻译回调（translateText 流程在宿主：结果面板） */
  onTranslateAction: (messageId: number) => void = (messageId: number): void => {
  };
  /** 选区翻译回调（F30：气泡文本可选，选区文本交宿主复用译文面板） */
  onTranslateSelection: (text: string) => void = (text: string): void => {
  };
  /** 已读时间回调（getMessageReadDate → toast 结果） */
  onReadInfoAction: (messageId: number) => void = (messageId: number): void => {
  };
  /** 多选模式（M7-D3）：true 时气泡点击=切换选中，业务点击全部短路 */
  selectionMode: boolean = false;
  /** 本条是否已选中（多选模式勾选标记） */
  selected: boolean = false;
  /** 进入多选（从本条开始）回调（M7-D3） */
  onEnterSelection: (messageId: number) => void = (messageId: number): void => {
  };
  /** 多选切换回调（M7-D3） */
  onToggleSelect: (messageId: number) => void = (messageId: number): void => {
  };
  /** 投票提交回调（F05：宿主走 setPollAnswer；optionIds 空数组 = 收回） */
  onPollVote: (messageId: number, poll: PollModel, optionIds: Array<number>) => void =
    (messageId: number, poll: PollModel, optionIds: Array<number>): void => {
  };
  /** reaction 增加/移除回调（M7-D1：宿主走 MessageStore.setReaction/removeReaction） */
  onReactionAdd: (messageId: number, emoji: string) => void =
    (messageId: number, emoji: string): void => {
  };
  onReactionRemove: (messageId: number, emoji: string) => void =
    (messageId: number, emoji: string): void => {
  };

  // ---------------- 下载态（FileDownloadStore 订阅） ----------------
  @State photoReady: boolean = false;
  @State photoUri: string = '';
  @State photoProgress: number = -1;
  @State photoFailed: boolean = false;
  @State thumbReady: boolean = false;
  @State thumbUri: string = '';
  @State videoProgress: number = -1;
  @State videoDownloading: boolean = false;
  @State docState: string = DocActionState.IDLE;
  @State docProgress: number = -1;
  // 语音/音频播放态（M6-6；AudioPlayerController 单例快照按 key 匹配刷新）
  @State voicePlaying: boolean = false;
  @State voicePositionMs: number = 0;
  @State voiceDurationMs: number = 0;
  @State voiceSpeed: number = 1;
  @State voiceFileReady: boolean = false;
  /** 本次展示周期内已上报过已听（openMessageContent 幂等去重） */
  private listenReported: boolean = false;
  // 贴纸/动图下载态（M6-7）
  /** 网页预览图本地路径（F07；缩略图或大图下载完成后填入） */
  @State albumTick: number = 0;
  /** 圆形视频封面重绘信号（F09） */
  @State videoNoteTick: number = 0;
  @State webImageReady: boolean = false;
  /** 预览图 data URI / file 路径（下载完成后由 store 提供） */
  @State webImageUri: string = '';
  /** 静态地图本地路径（F06：配置了高德 Key 才有；空 = 走灰底卡片） */
  @State mapPath: string = '';
  /** 悬停高亮（M7-C1：PC 鼠标 Enter/Leave，官方 message hover 语义） */
  @State hovered: boolean = false;
  @State stickerReady: boolean = false;
  /** TGS 动画解压/渲染失败 → 回退静态缩略图 */
  @State stickerTgsFailed: boolean = false;
  /** TGS 是否在视口内（决定播放/暂停） */
  @State stickerTgsInViewport: boolean = false;
  /** F10：自定义表情图片就绪计数（变化即重建，让 ImageSpan 生效） */
  @State emojiRev: number = 0;
  private readonly emojiObserver: () => void = (): void => {
    this.emojiRev += 1;
  };
  @State stickerThumbReady: boolean = false;
  @State animReady: boolean = false;
  @State animThumbReady: boolean = false;
  /** 动图点击待播（下载完成自动接续：GIF 就地自动播 / 视频拉起播放器） */
  private animRequested: boolean = false;
  /**
   * 用户已点击（下载完成即自动接续动作：视频播放 / 文件保存）。
   * 已知限制（M3-media 复审固化，不修）：组件私有标志在气泡滚出复用/重建后丢失，
   * 届时下载仍由 FileDownloadStore 层继续（无泄漏），仅"完成后自动拉起"不触发，
   * 用户再次点击即走 ready 快速路径；若需跨组件续动作可上移到 store 层（M5）。
   */
  private videoRequested: boolean = false;
  private docRequested: boolean = false;

  private readonly fileObserver: (fileId: number) => void = (fileId: number): void => {
    // 相册（F08）：任一成员文件状态变化即重绘拼图
    if (this.model.albumItems.length > 0 && fileId !== 0) {
      for (const item of this.model.albumItems) {
        if (item.fileId === fileId || item.videoFileId === fileId) {
          this.albumTick += 1;
          break;
        }
      }
    }
    if (this.model.videoNote !== null && fileId !== 0) {
      const note: VideoNoteModel = this.model.videoNote as VideoNoteModel;
      if (note.fileId === fileId || note.thumbFileId === fileId) {
        this.videoNoteTick += 1;
      }
    }
    if (fileId === this.model.photoFileId && fileId !== 0) {
      this.refreshPhotoState();
    } else if (fileId === this.model.videoThumbFileId && fileId !== 0) {
      this.refreshThumbState();
    } else if (fileId === this.model.videoFileId && fileId !== 0) {
      this.onVideoFileChanged();
    } else if (fileId === this.model.docFileId && fileId !== 0) {
      this.onDocFileChanged();
    } else if (fileId === this.model.audioFileId && fileId !== 0) {
      this.onAudioFileChanged();
    } else if (fileId === this.model.stickerFileId && fileId !== 0) {
      this.stickerReady = FileDownloadStore.getInstance().isReady(fileId);
    } else if (fileId === this.model.stickerThumbFileId && fileId !== 0) {
      this.stickerThumbReady = FileDownloadStore.getInstance().isReady(fileId);
    } else if (fileId === this.model.animFileId && fileId !== 0) {
      this.onAnimFileChanged();
    } else if (fileId === this.model.animThumbFileId && fileId !== 0) {
      this.animThumbReady = FileDownloadStore.getInstance().isReady(fileId);
    } else if (this.model.webPage !== null && fileId !== 0 &&
      (fileId === (this.model.webPage as WebPageModel).thumbFileId ||
        fileId === (this.model.webPage as WebPageModel).bigFileId)) {
      this.webImageReady = FileDownloadStore.getInstance().isReady(fileId);
      this.webImageUri = this.webImageReady ? FileDownloadStore.getInstance().getReadyUri(fileId) : '';
    }
  };

  private readonly audioObserver: (snapshot: AudioSnapshot) => void = (snapshot: AudioSnapshot): void => {
    if (snapshot.key !== this.audioKey()) {
      // 异 key 快照：复位本气泡全部播放态（互斥切换时停显/收滑条/复位倍速角标——PR18 审计 P2）
      this.voicePlaying = false;
      this.voicePositionMs = 0;
      this.voiceSpeed = 1;
      return;
    }
    this.voicePlaying = snapshot.state === AudioState.PLAYING;
    this.voicePositionMs = snapshot.positionMs;
    this.voiceDurationMs = snapshot.durationMs;
    this.voiceSpeed = snapshot.speed;
    if (this.voicePlaying && !this.listenReported && this.model.mediaKind === MediaKind.VOICE) {
      this.listenReported = true;
      MessageStore.getInstance().reportListened(this.model.chatId, this.model.messageId);
    }
  };

  aboutToAppear(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    store.addObserver(this.fileObserver);
    // F10：本消息带自定义表情 → 批量取贴纸（无则空转）
    CustomEmojiStore.getInstance().addObserver(this.emojiObserver);
    this.ensureCustomEmoji();
    AudioPlayerController.getInstance().addObserver(this.audioObserver);
    this.refreshPhotoState();
    this.refreshThumbState();
    this.refreshDocState();
    this.refreshAudioState();
    const dlStore: FileDownloadStore = FileDownloadStore.getInstance();
    this.stickerReady = this.model.stickerFileId !== 0 && dlStore.isReady(this.model.stickerFileId);
    this.stickerThumbReady = this.model.stickerThumbFileId !== 0 && dlStore.isReady(this.model.stickerThumbFileId);
    this.animReady = this.model.animFileId !== 0 && dlStore.isReady(this.model.animFileId);
    this.animThumbReady = this.model.animThumbFileId !== 0 && dlStore.isReady(this.model.animThumbFileId);
    if (this.model.webPage !== null) {
      const page: WebPageModel = this.model.webPage as WebPageModel;
      const target: number = page.largeLayout() ? page.bigFileId : page.thumbFileId;
      if (target !== 0 && !dlStore.isReady(target) && !dlStore.isFailed(target)) {
        dlStore.downloadFile(target, DownloadPriority.THUMBNAIL, 0, 0);
      }
      this.webImageReady = target !== 0 && dlStore.isReady(target);
      this.webImageUri = this.webImageReady ? dlStore.getReadyUri(target) : '';
    }
    // 自动预载：图片选中档 + 视频封面 + 语音（未听优先；语音文件小，全量预载）
    if (this.model.photoFileId !== 0 && !store.isReady(this.model.photoFileId) &&
      !store.isFailed(this.model.photoFileId)) {
      store.downloadFile(this.model.photoFileId, DownloadPriority.PHOTO, 0, 0);
    }
    // F09：圆形视频封面预载（圆内封面是主要可见内容）
    if (this.model.videoNote !== null) {
      const note: VideoNoteModel = this.model.videoNote as VideoNoteModel;
      if (note.thumbFileId !== 0 && !store.isReady(note.thumbFileId) && !store.isFailed(note.thumbFileId)) {
        store.downloadFile(note.thumbFileId, DownloadPriority.THUMBNAIL, 0, 0);
      }
    }
    if (this.model.videoThumbFileId !== 0 && !store.isReady(this.model.videoThumbFileId) &&
      !store.isFailed(this.model.videoThumbFileId)) {
      store.downloadFile(this.model.videoThumbFileId, DownloadPriority.THUMBNAIL, 0, 0);
    }
    if (this.model.audioFileId !== 0 && !store.isReady(this.model.audioFileId) &&
      !store.isFailed(this.model.audioFileId)) {
      store.downloadFile(this.model.audioFileId, DownloadPriority.THUMBNAIL, 0, 0);
    }
    // 贴纸：webp 与 tgs 预载本体（F11 起 tgs 由 lottie 播放，本体必须下载；
    // webm 仍不预载——平台无 webm 解封装，下载了也只能当缩略图）；缩略图全格式低优预载；
    // 动图：缩略图预载，本体 GIF 低优预载（下载完自动播放），非 GIF（mp4）点击才拉
    const stickerBodyNeeded: boolean = this.model.stickerFormat === TdType.STICKER_FORMAT_WEBP ||
      this.model.stickerFormat === TdType.STICKER_FORMAT_TGS;
    if (stickerBodyNeeded && this.model.stickerFileId !== 0 &&
      !store.isReady(this.model.stickerFileId) && !store.isFailed(this.model.stickerFileId)) {
      store.downloadFile(this.model.stickerFileId, DownloadPriority.THUMBNAIL, 0, 0);
    }
    if (this.model.stickerThumbFileId !== 0 && !store.isReady(this.model.stickerThumbFileId) &&
      !store.isFailed(this.model.stickerThumbFileId)) {
      store.downloadFile(this.model.stickerThumbFileId, DownloadPriority.THUMBNAIL, 0, 0);
    }
    if (this.model.animThumbFileId !== 0 && !store.isReady(this.model.animThumbFileId) &&
      !store.isFailed(this.model.animThumbFileId)) {
      store.downloadFile(this.model.animThumbFileId, DownloadPriority.THUMBNAIL, 0, 0);
    }
    if (this.model.animIsGif && this.model.animFileId !== 0 && !store.isReady(this.model.animFileId) &&
      !store.isFailed(this.model.animFileId)) {
      store.downloadFile(this.model.animFileId, DownloadPriority.THUMBNAIL, 0, 0);
    }
  }

  aboutToDisappear(): void {
    CustomEmojiStore.getInstance().removeObserver(this.emojiObserver);
    FileDownloadStore.getInstance().removeObserver(this.fileObserver);
    AudioPlayerController.getInstance().removeObserver(this.audioObserver);
  }

  build() {
    Column() {
    if (this.model.serviceText.length > 0) {
      this.serviceMessage()
    } else {
    Row({ space: 0 }) {
      if (this.model.isOutgoing) {
        Blank()
          .layoutWeight(1)
      }
      // incoming 侧发送者信息列（UI 打磨）：组尾头像（私聊=会话头像/群聊=首字母着色圆）
      if (!this.model.isOutgoing) {
        this.senderAvatar()
      }
      Stack({ alignContent: this.model.isOutgoing ? Alignment.BottomEnd : Alignment.BottomStart }) {
        // 多选勾选标记（M7-D3）：气泡左上角覆盖圈
        if (this.selectionMode) {
          Stack({ alignContent: Alignment.Center }) {
            Circle({ width: 20, height: 20 })
              .fill(this.selected ? ChatUi.ACCENT : '#30000000')
              .stroke(this.selected ? ChatUi.ACCENT : '#AAFFFFFF')
              .strokeWidth(1.5)
            if (this.selected) {
              Path()
                .width(10)
                .height(10)
                .commands('M2 5.5 L4.5 8 L8.5 2.5')
                .fillOpacity(0)
                .stroke('#FFFFFF')
                .strokeWidth(1.8)
                .strokeLineCap(LineCapStyle.Round)
            }
          }
          .width(20)
          .height(20)
          .translate({ x: -8, y: -8 })
        }
        // 尾巴（M7-C1/T4）：组尾 + 气泡型消息，按官方 9×18 轮廓重画
        // 置于 Stack 内会被 Stack/ListItem 裁剪成残片 → 改用 Column.overlay 绘制（见 tailOverlay）
        Column() {
        // 群聊发送者昵称（组首着色，仅非私聊 + incoming + 组首）
        if (!this.model.isOutgoing && this.model.senderName.length > 0 && !this.model.groupedWithPrev) {
          Text(this.model.senderName)
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.model.senderColor.length > 0 ? this.model.senderColor : ChatUi.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 6, bottom: 2 })
        }
        // 转发来源标签（M6-3）：forward_info 存在即显示（名称不可解析时仅「转发的消息」）
        if (this.model.forwarded) {
          Text(this.model.forwardFrom.length > 0 ? `转发的消息：${this.model.forwardFrom}` : '转发的消息')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.model.isOutgoing ? ChatUi.SERVICE_TEXT_OUT : ChatUi.SERVICE_TEXT_IN)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 8, right: 8, top: 6 })
        }
        // 回复引用条（M6-2）：所有气泡类型统一置顶
        if (this.model.replyToMessageId !== 0) {
          this.replyQuoteBar()
        }
        // 相册（F08）：>=2 张时渲染拼图；单张仍走原图片/视频气泡
        if (this.model.albumItems.length > 1) {
          this.albumBubble()
        } else if (this.model.videoNote !== null) {
          this.videoNoteBubble()
        } else if (this.model.mediaPlaceholder) {
          this.mediaPlaceholderBubble()
        } else if (this.model.location !== null) {
          this.locationBubble()
        } else if (this.model.contact !== null) {
          this.contactBubble()
        } else if (this.model.poll !== null) {
          // 投票（F05）：独立气泡内容，媒体分支不参与
          this.pollBubble()
        } else if (this.model.mediaKind === MediaKind.PHOTO || this.model.mediaKind === MediaKind.VIDEO) {
          this.mediaBubble()
          if (this.model.reactionEmojis.length > 0) {
            this.mediaReactionsRow()
          }
        } else if (this.model.mediaKind === MediaKind.DOCUMENT) {
          this.documentBubble()
        } else if (this.model.mediaKind === MediaKind.VOICE || this.model.mediaKind === MediaKind.AUDIO) {
          this.voiceBubble()
        } else if (this.model.mediaKind === MediaKind.STICKER) {
          this.stickerBubble()
          // 媒体类 reactions：独立小胶囊底板（M7-P 补齐不对称）
          if (this.model.reactionEmojis.length > 0) {
            this.mediaReactionsRow()
          }
        } else if (this.model.mediaKind === MediaKind.ANIMATION) {
          this.animationBubble()
          if (this.model.reactionEmojis.length > 0) {
            this.mediaReactionsRow()
          }
        } else {
          this.textBubble()
        }
      }
      // 外层不设 maxWidth（PR14 审计 P2-①）：Column 收敛到气泡宽度，引用条 width('100%')
      // 与气泡对齐；避免外层百分比与气泡自身 78% 嵌套把文本气泡压到 ~61% 行宽
      .borderRadius(13)
      .alignItems(HorizontalAlign.Start)
      // 气泡间距（对齐官方 pitch42-h34=8 再放宽一档，避免一屏内挤成一坨）：
      // 组内 8、跨组 12；底部留 4 让相邻两条之间不小于 12
      .margin({ top: this.model.groupedWithPrev ? 10 : 8, bottom: this.model.groupedWithPrev ? 6 : 8 })
      // 跳转高亮（M6-2/5）：短暂强调背景色（与气泡自身底色叠加由透明度保证可辨识）
      .backgroundColor(this.model.highlighted ? ChatUi.HIGHLIGHT_BG : Color.Transparent)
      // 尾巴：overlay 贴在气泡底角外侧（Path 命令铺满 6×10 声明框，故不再被裁成残片）
      .overlay(this.tailOverlay(), {
        align: this.model.isOutgoing ? Alignment.BottomEnd : Alignment.BottomStart
      })
      }
      if (!this.model.isOutgoing) {
        Blank()
          .layoutWeight(1)
      }
    }
    .width('100%')
    // 官方实测（窄窗 Linux 版）：incoming 左缘距分栏 16、outgoing 右缘距窗口 14~16，
    // 两侧都是 16 —— 自己发的消息不需要预留头像位（原右 56 是宽窗口径，明显偏大）
    .padding({ left: 16, right: 16, top: 0, bottom: 0 })
    // 多选模式：行点击切换选中（M7-D3；内部业务点击已短路）
    .onClick((): void => {
      if (this.selectionMode && this.model.messageId > 0) {
        this.onToggleSelect(this.model.messageId);
      }
    })
    // 悬停高亮（M7-C1）：PC 鼠标进入/离开本行时行底色微亮（官方 message hover 语义）。
    // 原实现误用 onMouse 的 ENTER_WINDOW/LEAVE_WINDOW（窗口级事件）：在窗口内换行不触发
    // LEAVE，高亮逐行残留成"斑马条"（2026-12-21 修复）——组件级用 onHover。
    .onHover((isHover: boolean): void => {
      this.hovered = isHover;
    })
    .backgroundColor(this.hovered ? '#0FFFFFFF' : Color.Transparent)
    // 消息上下文菜单（M6-2）：长按（触屏/触控板）与右键（PC 鼠标）双入口，沿 Index 会话菜单模式
    .bindContextMenu(this.bubbleMenu(), ResponseType.LongPress)
    .bindContextMenu(this.bubbleMenu(), ResponseType.RightClick)
    // 内联键盘（F12）：挂在本条消息正下方，随气泡同侧对齐
    if (this.model.botKeyboard !== null) {
      this.inlineKeyboard()
    }
    }
    }
    .width('100%')
  }

  /**
   * 服务消息（F28）：居中提示条（tdesktop history 服务消息形态）。
   * 官方参数：msgServicePadding(12,3,12,4) / msgServiceMargin(10,10,10,2) /
   * msgServiceFont = semiboldFont（14）/ 圆角 = minMessageHeight/2 —— 即**整条胶囊**
   * （HistoryServiceMsgRadius = (padding.top + fontHeight + padding.bottom) / 2），
   * 所以这里给一个远大于高度的半径，由框架裁成半高胶囊。
   */
  @Builder
  serviceMessage() {
    Row() {
      Text(this.model.serviceText)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 12, right: 12, top: 3, bottom: 4 })
        .borderRadius(999)
        .backgroundColor('#1FFFFFFF')
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ left: 10, right: 10, top: 10, bottom: 2 })
  }

  /**
   * incoming 侧头像（UI 打磨）：
   * - 组尾（!groupedWithNext）才渲染 34vp 头像（Telegram 桌面版语义），组内其余占位 34vp 保持缩进；
   * - 私聊：会话头像（chatAvatarFileId 下载 / mini / 首字母色环三级）；
   * - 群聊：发送者首字母 + senderColor 着色圆（精确头像挂 M7 用户头像体系）。
   * 头像自带 34vp 宽度，不与 Row space 叠加额外空隙。
   */
  @Builder
  senderAvatar() {
    Column() {
      Blank()
        .layoutWeight(1)
      if (!this.model.groupedWithNext) {
        ChatAvatar({
          chatId: this.model.chatId,
          title: this.model.senderName,
          avatarFileId: this.model.chatAvatarFileId,
          avatarMini: this.model.chatAvatarMini,
          bgColor: this.model.senderColor,
          avatarSize: 34,
          footprint: 33,
          letterFontSize: 15
        })
      }
    }
    .width(33)
    .margin({ right: 10 }) // 头像与气泡间距（官方实测 ~10，原为 0 贴死）
    .constraintSize({ minHeight: 33 })
  }

  /**
   * 组合圆角（UI 打磨）：基准 12；组内相邻侧收小到 4（贴近 Telegram 消息串联视觉）。
   * incoming 收左上/左下，outgoing 收右上/右下。
   */
  /**
   * 气泡型消息（text/document/voice）组尾显示尾巴（M7-C1）——尾挂在 sender 侧底角：该角归零
   * 与尾图无缝衔接。媒体尾巴按官方 skipBubbleTail 语义（history_view_photo.h:95 /
   * history_view_media_grouped.h:84）：贴底无 caption 的 photo/video 媒体角自圆 → 无尾；
   * 带 caption（媒体不贴底）→ 有尾；相册 Collinear(2-3) → 有尾、Grid(4+) → 圆角无尾。
   */
  private tailVisible(): boolean {
    if (this.model.groupedWithNext || this.model.reactionEmojis.length > 0) {
      return false;
    }
    const mk: MediaKind = this.model.mediaKind;
    if (mk === MediaKind.NONE || mk === MediaKind.DOCUMENT ||
      mk === MediaKind.VOICE || mk === MediaKind.AUDIO) {
      return true;
    }
    if (this.model.albumItems.length > 1) {
      return this.model.albumItems.length <= 3;
    }
    if (mk === MediaKind.PHOTO || mk === MediaKind.VIDEO) {
      return this.model.caption.length > 0;
    }
    return false;
  }

  /**
   * 气泡尾巴（tdesktop Resources/icons/bubble_tail.png 的 alpha 轮廓，@2x 12×20px = 6×10vp）。
   * 形状：右缘贴气泡侧边、下缘贴气泡底边，外缘自底部向左（外）上方收成弧。
   * 命令墨迹必须铺满 6×10 声明框（Path 按命令坐标直接绘制且按自身框裁剪，见 arkui-shape-icons）。
   */
  @Builder
  tailOverlay() {
    if (this.tailVisible()) {
      Image(this.model.isOutgoing ? $rawfile('bubble_tail_out.svg') : $rawfile('bubble_tail_in.svg'))
        .width(6)
        .height(10)
        .objectFit(ImageFit.Fill)
        .fillColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
        .translate({ x: this.model.isOutgoing ? 6 : -6 })
        .draggable(false)
    }
  }

  private groupedRadius(): BorderRadiuses {
    // tdesktop chat.style：bubbleRadiusLarge 16 / bubbleRadiusSmall = roundRadiusLarge 12
    const r: number = 16;
    const s: number = 12;
    // incoming 收左上/左下，outgoing 收右上/右下（组内相邻侧 5；BorderRadiuses 为对象接口）；
    // 尾侧底角：有尾巴时归零（官方 Tail 角语义）
    const tail: boolean = TAIL_RENDERED && this.tailVisible();
    const tl: number = !this.model.isOutgoing && this.model.groupedWithPrev ? s : r;
    const tr: number = this.model.isOutgoing && this.model.groupedWithPrev ? s : r;
    // 尾侧底角：有尾巴时归零（与尾图无缝衔接），否则组内相邻 5 / 组尾 15
    const br: number = this.model.isOutgoing ? (this.model.groupedWithNext ? s : (tail ? 0 : r)) : r;
    const bl: number = !this.model.isOutgoing ? (this.model.groupedWithNext ? s : (tail ? 0 : r)) : r;
    const radius: BorderRadiuses = { topLeft: tl, topRight: tr, bottomRight: br, bottomLeft: bl };
    return radius;
  }


  /** 气泡无描边（tdesktop Night 气泡为纯色块，无发丝边） */
  private bubbleBorder(): BorderOptions {
    return { width: 0 };
  }

  /**
   * reactions 芯片行（M7-D1）：气泡内底部（时间行上方）；chip = emoji + 计数胶囊，
   * 自己选中高亮描边；点击 chip = 未选→add / 已选→remove（回调宿主走 MessageStore）。
   */
  /** chips 核心（ForEach 复用：文本气泡内嵌 / 媒体独立底板两种容器） */
  @Builder
  reactionChipsCore() {
    ForEach(this.model.reactionEmojis, (emoji: string, index: number) => {
      Row({ space: 3 }) {
        Text(emoji)
          .fontSize(13)
        Text(`${this.model.reactionCounts[index]}`)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.model.reactionChosen[index] ? '#FFFFFF' : ChatUi.TEXT_SECONDARY)
      }
      .height(24)
      .padding({ left: 8, right: 8 })
      .borderRadius(12)
      .backgroundColor(this.model.reactionChosen[index] ? ChatUi.ACCENT : ChatUi.SEARCH_BG)
      .onClick((): void => {
        if (this.selectionMode) {
          return;
        }
        if (this.model.reactionChosen[index]) {
          this.onReactionRemove(this.model.messageId, emoji);
        } else {
          this.onReactionAdd(this.model.messageId, emoji);
        }
      })
    }, (emoji: string, index: number) => `${emoji}_${index}_${this.model.reactionCounts[index]}`)
  }

  /** 文本/文件/语音气泡：chips 内嵌底板（时间行上方） */
  @Builder
  reactionChipsRow() {
    Row({ space: 4 }) {
      this.reactionChipsCore()
    }
    .width('100%')
    .padding({ left: 8, top: 4, bottom: 2 })
    .alignItems(VerticalAlign.Center)
  }

  /** 媒体气泡：chips 独立小胶囊底板（官方媒体反应样式，M7-P 补齐不对称） */
  @Builder
  mediaReactionsRow() {
    Row({ space: 4 }) {
      this.reactionChipsCore()
    }
    .margin({ top: 4 })
    .padding({ left: 6, right: 6, top: 3, bottom: 3 })
    .borderRadius(14)
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .alignItems(VerticalAlign.Center)
  }

  /** 回复引用条：来源名 + 单行预览 + 左侧强调竖线；点击跳转源消息 */  @Builder
  replyQuoteBar() {
    Row({ space: 6 }) {
      Column()
        .width(3)
        .height(30)
        .borderRadius(5) // messageQuoteStyle.outline radius
        .backgroundColor(this.model.isOutgoing ? ChatUi.SERVICE_TEXT_OUT : ChatUi.SERVICE_TEXT_IN)
      Column({ space: 1 }) {
        Text(this.model.replyToName.length > 0 ? this.model.replyToName : '消息')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.model.isOutgoing ? ChatUi.SERVICE_TEXT_OUT : ChatUi.SERVICE_TEXT_IN)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.model.replyToPreview.length > 0 ? this.model.replyToPreview : '加载中…')
          .fontSize(12)
          .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 11, right: 6, top: 2, bottom: 2 }) // historyReplyPadding(11,2,6,2)
    .onClick((): void => {
      this.onReplyJump(this.model.replyToMessageId);
    })
  }

  /**
   * 消息上下文菜单（M6-2 建立，M6-3 增编辑/转发；条目顺序/图标对齐 tdesktop 5.7.2
   * history_view_context_menu.cpp FillContextMenu：回复→编辑→置顶→复制文本→复制链接
   * →转发→删除→选择；反应为触屏补充项，置于删除前）。
   * 复制直接走系统剪贴板（文本优先，媒体消息回退 caption，均无则不出菜单项）。
   * 编辑可用性客户端判定：自己发的 + 48h 内 + 有文本或 caption（服务端拒绝时 toast 透传，
   * getMessageProperties.can_be_edited 精确判定登记 M7 精化）。
   */
  @Builder
  bubbleMenu() {
    Menu() {
      if (!this.selectionMode) {
      // F30：右键/长按时存在文字选区 → 只弹「复制/翻译片段」（tdesktop 选区语义），
      // 整条消息菜单让位；无选区回退完整消息菜单
      if (this.selectionActive()) {
        MenuItem({
          content: '复制片段',
          symbolStartIcon: menuIconModifier($r('sys.symbol.doc_filled_on_doc'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.copySelection();
          })
        MenuItem({
          content: '翻译片段',
          symbolStartIcon: menuIconModifier($r('sys.symbol.translate'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.onTranslateSelection(
              this.currentSelectionText(this.selPlain, this.selSegments));
          })
      } else {
      if (this.model.messageId > 0 && this.model.sendState !== BubbleSendState.SENDING &&
        this.model.sendState !== BubbleSendState.FAILED) {
        // 仅已确认消息可回复：对 yet-unsent/local 消息回复会让 TDLib 生成非法 reply_to
        // （MessageInputReplyTo.cpp 上游 LOG(FATAL)，2026-12-21 崩溃循环实证）
        MenuItem({
          content: '回复',
          symbolStartIcon: menuIconModifier($r('sys.symbol.arrowshape_turn_up_left'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.onReplyAction(this.model.messageId);
          })
      }
      if (this.editable()) {
        MenuItem({
          content: '编辑',
          symbolStartIcon: menuIconModifier($r('sys.symbol.doc_plaintext_and_pencil'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.onEditAction(this.model.messageId);
          })
      }
      // F13 语音转写：仅语音消息 + 尚未有完整结果时提供（官方文案「转写语音」）
      if (this.model.mediaKind === MediaKind.VOICE && this.model.voiceTranscriptState !== 'text' &&
        this.model.voiceTranscriptState !== 'pending') {
        MenuItem({
          content: '转写语音',
          symbolStartIcon: menuIconModifier($r('sys.symbol.doc_plaintext'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.requestTranscript();
          })
      }
      MenuItem({
        content: this.model.messageId === this.chatPinnedId ? '取消置顶' : '置顶',
        symbolStartIcon: menuIconModifier(
          this.model.messageId === this.chatPinnedId ?
            $r('sys.symbol.pin_slash') : $r('sys.symbol.pin'), ChatUi.TEXT_PRIMARY)
      })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.onPinToggle(this.model.messageId, this.model.messageId !== this.chatPinnedId);
        })
      if (this.mediaDownloading()) {
        MenuItem({
          content: '取消下载',
          symbolStartIcon: menuIconModifier($r('sys.symbol.xmark_circle'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.cancelMediaDownload();
          })
      } else if (this.mediaSaveReady()) {
        MenuItem({
          content: '另存为…',
          symbolStartIcon: menuIconModifier($r('sys.symbol.arrow_down_to_line'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.saveMediaFile();
          })
      }
      if (this.model.mediaKind === MediaKind.PHOTO && this.mediaSaveReady()) {
        MenuItem({
          content: '复制图片',
          symbolStartIcon: menuIconModifier($r('sys.symbol.doc_filled_on_doc'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.copyPhotoImage();
          })
      }
      if (this.copyableText().length > 0) {
        MenuItem({
          content: '复制文本',
          symbolStartIcon: menuIconModifier($r('sys.symbol.doc_filled_on_doc'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.copyToClipboard();
          })
      }
      if (this.model.text.length > 0) {
        MenuItem({
          content: '翻译',
          symbolStartIcon: menuIconModifier($r('sys.symbol.translate'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.onTranslateAction(this.model.messageId);
          })
      }
      if (this.firstLink().length > 0) {
        MenuItem({
          content: '复制链接',
          symbolStartIcon: menuIconModifier($r('sys.symbol.link'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.copyLink();
          })
      }
      MenuItem({
        content: '转发',
        symbolStartIcon: menuIconModifier($r('sys.symbol.arrowshape_turn_up_right'), ChatUi.TEXT_PRIMARY)
      })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.onForwardAction(this.model.messageId);
        })
      // 触屏无 hover 反应条，保留「反应」菜单项（Linux 桌面为悬停快捷反应）
      MenuItem({
        content: '反应',
        symbolStartIcon: menuIconModifier($r('sys.symbol.face_smiling'), ChatUi.TEXT_PRIMARY)
      })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.onReactionPicker(this.model.messageId);
        })
      MenuItem({
        content: '删除',
        symbolStartIcon: menuIconModifier($r('sys.symbol.trash'), ChatUi.BUBBLE_ERROR)
      })
        .contentFontColor(ChatUi.BUBBLE_ERROR)
        .onClick((): void => {
          this.onDeleteAction(this.model.messageId);
        })
      if (!this.model.isOutgoing && this.model.messageId > 0 && !this.chatReportBlocked) {
        MenuItem({
          content: '举报',
          symbolStartIcon: menuIconModifier($r('sys.symbol.flag'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.onReportAction(this.model.messageId);
          })
      }
      MenuItem({
        content: '选择',
        symbolStartIcon: menuIconModifier($r('sys.symbol.checkmark_circle'), ChatUi.TEXT_PRIMARY)
      })
        .contentFontColor(ChatUi.TEXT_PRIMARY)
        .onClick((): void => {
          this.onEnterSelection(this.model.messageId);
        })
      if (this.model.isOutgoing && this.model.messageId > 0 &&
        this.model.sendState === BubbleSendState.SENT) {
        MenuItem({
          content: '已读时间',
          symbolStartIcon: menuIconModifier($r('sys.symbol.clock'), ChatUi.TEXT_PRIMARY)
        })
          .contentFontColor(ChatUi.TEXT_PRIMARY)
          .onClick((): void => {
            this.onReadInfoAction(this.model.messageId);
          })
      }
      }
      }
    }
    // 应用为固定深色视觉，Menu 默认底色跟随系统会跳浅色——显式对齐列表底色
    .backgroundColor(ChatUi.LIST_BG)
    .radius(ChatUi.MENU_RADIUS)
  }

  /** 当前媒体文件 id（另存为/取消下载的公共目标；非媒体消息为 0） */
  private mediaFileId(): number {
    switch (this.model.mediaKind) {
      case MediaKind.VOICE:
      case MediaKind.AUDIO:
        return this.model.audioFileId;
      case MediaKind.PHOTO:
        return this.model.photoFileId;
      case MediaKind.VIDEO:
        return this.model.videoFileId;
      case MediaKind.DOCUMENT:
        return this.model.docFileId;
      case MediaKind.STICKER:
        return this.model.stickerFileId;
      case MediaKind.ANIMATION:
        return this.model.animFileId;
      default:
        return 0;
    }
  }

  /** 「另存为…」可用：媒体文件已下载到本地 */
  private mediaSaveReady(): boolean {
    const fileId: number = this.mediaFileId();
    return fileId !== 0 && FileDownloadStore.getInstance().isReady(fileId);
  }

  /** 「取消下载」可用：媒体文件正在下载（官方 document->loading() 口径） */
  private mediaDownloading(): boolean {
    const fileId: number = this.mediaFileId();
    return fileId !== 0 && FileDownloadStore.getInstance().isActive(fileId);
  }

  /** 另存为文件名：文档用服务器原名；其余按类型_消息id + 本地扩展名 */
  private mediaSaveName(): string {
    if (this.model.docFileName.length > 0) {
      return this.model.docFileName;
    }
    const path: string = FileDownloadStore.getInstance().getLocalPath(this.mediaFileId());
    const dot: number = path.lastIndexOf('.');
    const ext: string = (dot > 0 && path.length - dot <= 8) ? path.substring(dot) : '';
    let prefix: string = 'file';
    if (this.model.mediaKind === MediaKind.VOICE) {
      prefix = 'voice';
    } else if (this.model.mediaKind === MediaKind.AUDIO) {
      prefix = 'audio';
    } else if (this.model.mediaKind === MediaKind.PHOTO) {
      prefix = 'photo';
    } else if (this.model.mediaKind === MediaKind.VIDEO) {
      prefix = 'video';
    } else if (this.model.mediaKind === MediaKind.STICKER) {
      prefix = 'sticker';
    } else if (this.model.mediaKind === MediaKind.ANIMATION) {
      prefix = 'animation';
    }
    return `${prefix}_${this.model.messageId}${ext}`;
  }

  /** 另存为…：MediaSaver 系统保存对话框（与文档气泡保存同路径） */
  private saveMediaFile(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const path: string = store.getLocalPath(this.mediaFileId());
    const hostContext: Object | undefined = this.getUIContext().getHostContext();
    if (path.length === 0 || hostContext === undefined) {
      return;
    }
    const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
    MediaSaver.saveDocument(context, path, this.mediaSaveName())
      .then((result: string): void => {
        if (result === SaveResult.SAVED) {
          this.getUIContext().getPromptAction().showToast({ message: '已保存', duration: 2000 });
        }
      })
      .catch((): void => {
      });
  }

  /** 复制图片：photo 文件 → PixelMap → 系统剪贴板（官方 CopyImage） */
  private async copyPhotoImage(): Promise<void> {
    const fileId: number = this.model.photoFileId;
    if (fileId === 0 || !FileDownloadStore.getInstance().isReady(fileId)) {
      return;
    }
    const path: string = FileDownloadStore.getInstance().getLocalPath(fileId);
    if (path.length === 0) {
      return;
    }
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const source: image.ImageSource = image.createImageSource(file.fd);
      const pixelMap: image.PixelMap = await source.createPixelMap();
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_PIXELMAP, pixelMap);
      await pasteboard.getSystemPasteboard().setData(data);
      this.getUIContext().getPromptAction().showToast({ message: '已复制图片', duration: 2000 });
    } catch (err) {
      hilog.error(0x0012, 'MessageBubble', 'copyPhotoImage fail: %{public}s',
        (err as Error).message);
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
    }
  }

  /** 取消下载：TDLib cancelDownloadFile（only_if_pending=false） */
  private cancelMediaDownload(): void {
    const fileId: number = this.mediaFileId();
    if (fileId === 0) {
      return;
    }
    FileDownloadStore.getInstance().cancelDownload(fileId);
  }

  /** 消息内首个链接（http/https，官方「复制链接」对链接实体的入口） */
  private firstLink(): string {
    const match: RegExpMatchArray | null = this.copyableText().match(/https?:\/\/[^\s]+/);
    return match === null ? '' : match[0];
  }

  /** 复制链接到剪贴板 */
  private copyLink(): void {
    const link: string = this.firstLink();
    if (link.length === 0) {
      return;
    }
    const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, link);
    pasteboard.getSystemPasteboard().setData(data).catch((): void => {
    });
  }

  /**
   * 编辑可用性：自己发的 + 有可编辑文本（正文或 caption）+ 服务端 can_be_edited。
   * 属性未取回时退化为 48h 估算（免费/付费账号窗口不同，估算只作过渡）。
   */
  private editable(): boolean {
    if (!this.model.isOutgoing || this.model.messageId <= 0) {
      return false;
    }
    if (this.copyableText().length === 0) {
      return false;
    }
    if (this.model.editState === 1) {
      return true;
    }
    if (this.model.editState === 2) {
      return false;
    }
    const ageSeconds: number = Math.floor(Date.now() / 1000) - this.model.dateSeconds;
    return ageSeconds >= 0 && ageSeconds < EDIT_WINDOW_SECONDS;
  }

  /** 可复制文本：消息正文 > 媒体 caption > 空（空则不出菜单项） */
  private copyableText(): string {
    if (this.model.text.length > 0) {
      return this.model.text;
    }
    return this.model.caption;
  }

  private copyToClipboard(): void {
    const text: string = this.copyableText();
    if (text.length === 0) {
      return;
    }
    const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).catch((): void => {
    });
  }

  // ---------------- 图片 / 视频气泡（无边框纯图） ----------------

  @Builder
  mediaBubble() {
    Column() {
      Stack({ alignContent: Alignment.BottomEnd }) {
        Column() {
          Stack({ alignContent: Alignment.Center }) {
            if (this.mediaSrc().length > 0) {
              Image(this.mediaSrc())
                .objectFit(ImageFit.Cover)
                .width(MEDIA_WIDTH)
                .height(this.mediaHeight())
                // 解码降采样（M3-media 复审修复）：仅目标小于源图时生效（mini 小图不受影响，
                // 无放大副作用）。上限取展示尺寸 2 倍（240vp 宽 / 320vp 高上限），1080 档照片
                // 解码内存约降 3/4，画质在 240vp 泡内无肉眼差异；全屏预览走独立 Image 不受限
                .sourceSize({ width: MEDIA_WIDTH * 2, height: MEDIA_MAX_HEIGHT * 2 })
                // 官方 captioned 媒体不贴气泡底：底角融入 caption 区（归零）；贴底裸图保持全圆角
                .borderRadius(this.model.caption.length > 0
                  ? { topLeft: 12, topRight: 12, bottomLeft: 0, bottomRight: 0 } : 12)
                .clip(true)
            } else {
              // 无任何可显示源（minithumbnail 也缺）：灰底占位（不崩溃兜底）
              Stack({ alignContent: Alignment.Center }) {
                Text(this.model.mediaKind === MediaKind.VIDEO ? '[视频]' : '[图片]')
                  .fontSize(13)
                  .fontColor(ChatUi.TEXT_SECONDARY)
              }
              .width(MEDIA_WIDTH)
              .height(this.mediaHeight())
              .borderRadius(this.model.caption.length > 0
                ? { topLeft: 12, topRight: 12, bottomLeft: 0, bottomRight: 0 } : 12)
              .backgroundColor(ChatUi.SEARCH_BG)
            }

            // 下载中：中心进度胶囊（有 minithumbnail 底图时半透明遮罩）
            if (this.mediaProgressText().length > 0) {
              Text(this.mediaProgressText())
                .fontSize(12)
                .fontColor('#FFFFFF')
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(11)
                .backgroundColor('#88000000')
            }

            // 视频播放按钮覆盖
            if (this.model.mediaKind === MediaKind.VIDEO) {
              Stack({ alignContent: Alignment.Center }) {
                Circle({ width: 46, height: 46 })
                  .fill('#66000000')
                PlayIcon({ iconSize: 18, iconColor: '#FFFFFF' })
              }
              .width(46)
              .height(46)
            }

            // 视频时长角标（左上）
            if (this.model.mediaKind === MediaKind.VIDEO && this.model.videoDurationText.length > 0) {
              Text(this.model.videoDurationText)
                .fontSize(11)
                .fontColor('#FFFFFF')
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(7)
                .backgroundColor('#54000000')
                .position({ x: 8, y: 8 })
            }
          }

          if (this.model.caption.length > 0) {
            Column() {
              this.richBody(this.model.captionSegments, this.model.caption, 16, 21)
            }
            .alignItems(HorizontalAlign.Start)
            .margin({ top: 5, left: 11, right: 11 }) // mediaCaptionSkip（入泡后左右对齐官方 padding）
          }

          if (this.model.sendState === BubbleSendState.FAILED) {
            Text(this.model.errorText.length > 0 ? this.model.errorText : '发送失败')
              .fontSize(11)
              .maxLines(1)
              .fontColor(ChatUi.BUBBLE_ERROR)
              .margin({ top: 2, left: 4 })
          }
        }
        .alignItems(HorizontalAlign.Start)

        // 底部时间覆盖层（官方：仅贴底无 caption 媒体把时间盖在图上；captioned 走泡内时间行）
        if (this.model.caption.length === 0) {
          Row({ space: 4 }) {
            Text(this.model.timeText)
              .fontSize(12)
              .fontColor('#FFFFFF')
            this.stateMark()
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor('#54000000')
          .margin(4)
        }
      }
      .constraintSize({ maxWidth: 464 })

      // captioned：时间行在 caption 下方泡内右对齐（官方样式）；不写 width('100%')——
      // 百分比会 hug 失效把气泡拉满全宽（F35 同款陷阱）
      if (this.model.caption.length > 0) {
        Row() {
          this.bubbleTimeRow()
        }
        .padding({ left: 11, right: 11, top: 4, bottom: 8 })
      }
    }
    .alignItems(this.model.isOutgoing ? HorizontalAlign.End : HorizontalAlign.Start)
    // F25：captioned 媒体为真气泡（官方 caption 区承载 msgInBg/OutBg + 尾巴）；贴底裸图无泡
    .backgroundColor(this.model.caption.length > 0
      ? (this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN) : Color.Transparent)
    .constraintSize({ maxWidth: this.model.caption.length > 0 ? MEDIA_WIDTH : undefined })
    .borderRadius(this.model.caption.length > 0 ? this.groupedRadius() : 0)
    .shadow({
      radius: 2,
      color: this.model.caption.length > 0
        ? (this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN)
        : '#00000000',
      offsetX: 0,
      offsetY: 2
    })
    .onClick((): void => {
      if (this.consumeLinkClick()) {
        return; // 链接切片点击已消费（见 linkClickConsumed 注释）
      }
      if (this.model.mediaKind === MediaKind.VIDEO) {
        this.handleVideoClick();
      } else {
        this.handlePhotoClick();
      }
    })
  }

  // ---------------- 语音/音频气泡（M6-6） ----------------

  /**
   * 语音/音频气泡：官方 msgFileLayout 1:1（固定 377×60）。
   * 44×44 白色播放钮（加载完成态无圆圈）+ 波形带（y8..25）+ 时长行（statustop 34）
   * + 未听蓝点 7px / 倍速角标 + 右下时间与已读标记。
   * 播放钮：未就绪 → 高优下载（完成自动开播）；就绪 → toggle 播放/暂停。点击波形 seek。
   */
  @Builder
  voiceBubble() {
    Column() {
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          if (this.voicePlaying) {
            PauseIcon()
          } else {
            PlayIcon()
          }
        }
        .width(44)
        .height(44)
        .onClick((): void => {
          this.handleVoiceClick();
        })

        Column() {
          if (this.model.mediaKind === MediaKind.AUDIO && this.model.audioTitle.length > 0) {
            Text(this.model.audioTitle)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ bottom: 2 })
          }
          if (this.voiceBars().length > 0) {
            // 波形带（y8..25）：条宽 2 / 间距 1 / 高 3..17（msgWaveformBar/Skip/Min/Max）
            // 官方 PaintWaveform：已播亮色 / 未播暗色，进度边界条像素级左右分色
            //（每条 Stack = 暗底满宽 + 亮色按 activeWidth 截断 → 边界自然左亮右暗）
            Row({ space: 1 }) {
              ForEach(this.voiceBars(), (bar: number, index: number) => {
                Stack({ alignContent: Alignment.TopStart }) {
                  Column()
                    .width(2)
                    .height(this.voiceBarHeight(bar))
                    .borderRadius(1)
                    .backgroundColor(this.voiceBarInactiveColor())
                  if (this.voiceBarActivePortion(index) > 0) {
                    Column()
                      .width(this.voiceBarActivePortion(index))
                      .height(this.voiceBarHeight(bar))
                      .borderRadius(1)
                      .backgroundColor(this.voiceBarActiveColor())
                  }
                }
                .width(2)
                .height(this.voiceBarHeight(bar))
              }, (bar: number, index: number) =>
                `${index}_${bar}_${this.voiceBarActivePortion(index).toFixed(1)}`)
            }
            .height(17)
            .alignItems(VerticalAlign.Center)
            .onClick((event: ClickEvent): void => {
              this.handleWaveSeek(event);
            })
          } else {
            // 无 waveform 数据（发送侧未带波形）：退化为细进度条，
            // 同样承担播放进度显示与点击 seek，几何沿用 17 带高
            Stack({ alignContent: Alignment.Start }) {
              Column()
                .width('100%')
                .height(3)
                .borderRadius(1.5)
                .backgroundColor(this.voiceBarInactiveColor())
              if (this.voiceProgressRatio() > 0) {
                Column()
                  .width(this.voiceProgressPercent())
                  .height(3)
                  .borderRadius(1.5)
                  .backgroundColor(this.voiceBarActiveColor())
              }
            }
            .height(17)
            .width('100%')
            .onAreaChange((oldArea: Area, newArea: Area): void => {
              this.waveBandWidth = Number(newArea.width);
            })
            .onClick((event: ClickEvent): void => {
              this.handleWaveSeek(event);
            })
          }

          // 时长行（statustop 34）：左=时长+未听点/倍速；右=时间+已读标记
          Row() {
            Row({ space: 5 }) {
              Text(this.voiceTimeText())
                .fontSize(13)
                .lineHeight(16)
                .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
              if (this.model.voiceUnheard && !this.voicePlaying) {
                Circle({ width: 7, height: 7 })
                  .fill(this.model.isOutgoing ? '#4C9CE2' : '#3F96D0')
              } else if (this.voicePlaying || this.voiceSpeed !== 1) {
                Text(`${this.voiceSpeed}x`)
                  .fontSize(13)
                  .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
                  .onClick((): void => {
                    if (this.selectionMode) {
                      return;
                    }
                    AudioPlayerController.getInstance().cycleSpeed(this.audioKey());
                  })
              }
            }
            .alignItems(VerticalAlign.Center)

            Row({ space: 4 }) {
              if (this.model.edited) {
                Text('已编辑')
                  .fontSize(12)
                  .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
              }
              Text(this.model.timeText)
                .fontSize(12)
                .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
              this.stateMark()
            }
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .justifyContent(FlexAlign.SpaceBetween)
          .alignItems(VerticalAlign.Center)
          .margin({ top: 9 })
        }
        .margin({ left: 11 })
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .alignItems(VerticalAlign.Top)

      if (this.model.sendState === BubbleSendState.FAILED) {
        Text(this.model.errorText.length > 0 ? this.model.errorText : '发送失败')
          .fontSize(10)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '60%' })
          .fontColor(ChatUi.BUBBLE_ERROR)
          .margin({ top: 2 })
      }
      // F13 语音转写结果（官方：转写文本贴在语音气泡下方，同色系、上下留 6）
      if (this.model.voiceTranscriptState !== 'none') {
        Column() {
          Divider()
            .strokeWidth(0.5)
            .color(this.model.isOutgoing ? '#33FFFFFF' : '#22000000')
            .margin({ bottom: 6 })
          Text(this.transcriptText())
            .fontSize(13)
            .lineHeight(18)
            .width('100%')
            .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.TEXT_PRIMARY)
            .copyOption(CopyOptions.LocalDevice)
            .maxLines(8)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .margin({ top: 8 })
      }
      if (this.model.reactionEmojis.length > 0) {
        this.reactionChipsRow()
      }
    }
    // msgFileLayout margins(12,8,10,8)；语音气泡固定宽 377（100 条×3-1 + 22 + 44 + 11）
    .width(377)
    .padding({ left: 12, right: 10, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    .border(this.bubbleBorder())
  }

  /** F13：请求转写（结果由 TDLib 推 updateMessageContent；失败 toast 透传） */
  private requestTranscript(): void {
    if (this.model.chatId === 0 || this.model.messageId <= 0) {
      return;
    }
    MessageStore.getInstance().recognizeSpeech(this.model.chatId, this.model.messageId)
      .catch((reason: string): void => {
        this.getUIContext().getPromptAction().showToast({
          message: reason.length > 0 ? reason : '转写失败',
          duration: 2000
        });
      });
  }

  /** F13：转写区文案（pending 显示部分结果或「转写中…」，error 显示失败） */
  private transcriptText(): string {
    if (this.model.voiceTranscriptState === 'pending') {
      return this.model.voiceTranscript.length > 0 ? `${this.model.voiceTranscript}…` : '转写中…';
    }
    if (this.model.voiceTranscriptState === 'error') {
      return '转写失败';
    }
    return this.model.voiceTranscript;
  }

  /** 播放目标 key（chatId:messageId；AudioPlayerController 互斥匹配用） */
  private audioKey(): string {
    return `${this.model.chatId}:${this.model.messageId}`;
  }

  private handleVoiceClick(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.audioFileId;
    if (fileId === 0) {
      return;
    }
    if (store.isReady(fileId)) {
      AudioPlayerController.getInstance().toggle(this.audioKey(), store.getLocalPath(fileId));
      return;
    }
    if (!store.isActive(fileId) || store.isFailed(fileId)) {
      store.downloadFile(fileId, DownloadPriority.USER_ACTION, 0, 0);
    }
    // 点击触发下载 → 完成后自动开播（onAudioFileChanged 消费）
    this.voicePendingPlay = true;
  }

  /** 点击波形/进度条 seek：点击 x / 总宽 → 比例 × 总时长（官方播放中点击波形拖动定位） */
  private handleWaveSeek(event: ClickEvent): void {
    const bars: Array<number> = this.voiceBars();
    const width: number = bars.length > 0 ? bars.length * 3 - 1 : this.waveBandWidth;
    if (width <= 0 || !this.voiceFileReady) {
      return;
    }
    const total: number = this.voiceDurationMs > 0 ? this.voiceDurationMs : this.parseDurationText();
    if (total <= 0) {
      return;
    }
    const ratio: number = Math.min(1, Math.max(0, event.x / width));
    AudioPlayerController.getInstance().seek(this.audioKey(), Math.floor(ratio * total));
  }

  private onAudioFileChanged(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    this.voiceFileReady = store.isReady(this.model.audioFileId);
    // 用户点击触发的下载完成 → 自动开播（videoRequested 同思路的本地标志）
    if (this.voiceFileReady && this.voicePendingPlay) {
      this.voicePendingPlay = false;
      AudioPlayerController.getInstance().toggle(this.audioKey(), store.getLocalPath(this.model.audioFileId));
    }
  }

  private voicePendingPlay: boolean = false;

  private refreshAudioState(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    this.voiceFileReady = this.model.audioFileId !== 0 && store.isReady(this.model.audioFileId);
    const controller: AudioPlayerController = AudioPlayerController.getInstance();
    if (controller.getActiveKey() === this.audioKey()) {
      this.voicePlaying = controller.getState() === AudioState.PLAYING;
    }
  }

  /**
   * 波形解码：base64 → 连续 5bit LSB 位流样本（第 i 个样本 bit 偏移 = i*5，跨字节拼接）
   * → 归一化到 4..28vp 条高，重采样为 ~44 根。PR 计划审计 R2 P1-4 修正算法。
   */
  private static decodeWaveform(waveform: string): Array<number> {
    if (waveform.length === 0) {
      return [];
    }
    let bytes: Uint8Array;
    try {
      const helper: util.Base64Helper = new util.Base64Helper();
      bytes = helper.decodeSync(waveform);
    } catch (err) {
      hilog.error(0x0012, 'VoiceBubble', 'waveform base64 decode fail: %{public}s len=%{public}d',
        (err as Error).message, waveform.length);
      return [];
    }
    const totalBits: number = bytes.length * 8;
    const sampleCount: number = Math.floor(totalBits / 5);
    if (sampleCount === 0) {
      hilog.error(0x0012, 'VoiceBubble', 'waveform empty samples: bytes=%{public}d', bytes.length);
      return [];
    }
    const samples: Array<number> = new Array<number>();
    for (let i: number = 0; i < sampleCount; i++) {
      const bitOffset: number = i * 5;
      const byteIndex: number = bitOffset >> 3;
      const bitInByte: number = bitOffset & 7;
      let value: number = bytes[byteIndex] >> bitInByte;
      const spill: number = bitInByte + 5 - 8;
      if (spill > 0 && byteIndex + 1 < bytes.length) {
        value |= bytes[byteIndex + 1] << (8 - bitInByte);
      }
      samples.push(value & 0x1F);
    }
    return samples;
  }

  /**
   * 波形展示条：全量样本直接渲染（官方 kWaveformSamplesCount=100，不重采样），
   * 归一化 3..17（msgWaveformMin/Max）；条宽 2 间距 1 → 宽 = n×3-1。
   */
  private voiceBars(): Array<number> {
    if (this.model.voiceWaveform.length === 0) {
      hilog.info(0x0012, 'VoiceBubble', 'voiceBars: waveform empty msg=%{public}d', this.model.messageId);
      return [];
    }
    if (this.voiceBarCache === null) {
      const samples: Array<number> = MessageBubble.decodeWaveform(this.model.voiceWaveform);
      const bars: Array<number> = new Array<number>();
      for (let i: number = 0; i < samples.length; i++) {
        // 归一化：5bit 值域 0..31 → 3..17
        bars.push(3 + Math.round(samples[i] * 14 / 31));
      }
      this.voiceBarCache = bars;
    }
    return this.voiceBarCache;
  }

  private voiceBarCache: Array<number> | null = null;

  private voiceBarHeight(bar: number): number {
    return bar;
  }

  /**
   * 播放进度比例（对齐官方 PaintWaveform 的 progress 语义）：
   * - 收到的、未听、未播放 → 1（波形全亮，官方 incomingUnread 口径）
   * - 播放/暂停后 → position / duration
   * - duration 未知（prepared 前）→ 0（全暗）
   */
  private voiceProgressRatio(): number {
    if (!this.model.isOutgoing && this.model.voiceUnheard && !this.voicePlaying) {
      return 1;
    }
    if (this.voiceDurationMs <= 0) {
      return 0;
    }
    const ratio: number = this.voicePositionMs / this.voiceDurationMs;
    return Math.min(1, Math.max(0, ratio));
  }

  /**
   * 第 index 根条的已播宽度（0..2vp）：官方边界条像素级左右分色的等价实现。
   * 官方：activeWidth = round(availableWidth * progress)，条内 [0,leftWidth) 亮。
   */
  private voiceBarActivePortion(index: number): number {
    const width: number = this.voiceWaveWidth();
    if (width <= 0) {
      return 0;
    }
    const barLeft: number = index * 3;
    return Math.min(2, Math.max(0, width * this.voiceProgressRatio() - barLeft));
  }

  /** 波形总宽（100 条 × (2+1) − 末条无间隙） */
  private voiceWaveWidth(): number {
    const count: number = this.voiceBars().length;
    return count <= 0 ? 0 : count * 3 - 1;
  }

  /** 进度条宽度百分比（无波形退化形态用） */
  private voiceProgressPercent(): string {
    return `${(this.voiceProgressRatio() * 100).toFixed(1)}%`;
  }

  /** 无波形时进度条带宽（vp，onAreaChange 实测，seek 比例换算用） */
  private waveBandWidth: number = 0;

  private voiceBarActiveColor(): string {
    return this.model.isOutgoing ? ChatUi.WAVE_OUT_ACTIVE : ChatUi.WAVE_IN_ACTIVE;
  }

  private voiceBarInactiveColor(): string {
    return this.model.isOutgoing ? ChatUi.WAVE_OUT_INACTIVE : ChatUi.WAVE_IN_INACTIVE;
  }

  /** 播放时间文本（播放中 显示 已播/总长；静止显示总长） */
  private voiceTimeText(): string {
    // 总长未知（prepared 前无 duration）：降级显示消息自带时长文本
    if (this.model.audioDurationText.length > 0 && this.voiceDurationMs <= 0) {
      return this.model.audioDurationText;
    }
    const total: number = this.voiceDurationMs > 0 ? this.voiceDurationMs : this.parseDurationText();
    const played: number = Math.min(this.voicePositionMs, total > 0 ? total : this.voicePositionMs);
    const playedText: string = MessageBubble.formatMs(played);
    if (this.voicePlaying && total > 0) {
      return `${playedText} / ${MessageBubble.formatMs(total)}`;
    }
    if (total > 0) {
      return MessageBubble.formatMs(total);
    }
    return this.model.audioDurationText;
  }

  /** audioDurationText（m:ss）→ 毫秒（时长未知时估算进度用） */
  private parseDurationText(): number {
    const parts: Array<string> = this.model.audioDurationText.split(':');
    if (parts.length === 2) {
      const minutes: number = Number(parts[0]);
      const seconds: number = Number(parts[1]);
      if (Number.isFinite(minutes) && Number.isFinite(seconds)) {
        return Math.floor((minutes * 60 + seconds) * 1000);
      }
    }
    return 0;
  }

  private static formatMs(ms: number): string {
    const totalSeconds: number = Math.floor(ms / 1000);
    const minutes: number = Math.floor(totalSeconds / 60);
    const seconds: number = totalSeconds % 60;
    return `${minutes}:${seconds < 10 ? '0' : ''}${seconds}`;
  }

  // ---------------- 贴纸与 GIF 气泡（M6-7） ----------------

  /** 贴纸展示尺寸：clamp 160vp 等比（原图 512 常见） */
  private stickerDisplaySize(): number {
    const w: number = this.model.stickerWidth > 0 ? this.model.stickerWidth : 512;
    const h: number = this.model.stickerHeight > 0 ? this.model.stickerHeight : 512;
    return Math.min(160, Math.max(96, Math.round(Math.min(w, h) * 160 / 512)));
  }

  /**
   * 贴纸气泡（无气泡底板）：webp 直渲；tgs/webm 静态缩略图 + 右下「动效」角标
   * （动画渲染挂 M7：tgs 需 lottie 依赖、webm 需 AVPlayer VP9 验证，本批不冒进）。
   */
  @Builder
  stickerBubble() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      // F11：TGS 动画贴纸（gzip lottie）——本体就绪且未失败时交给 lottie 渲染
      if (this.shouldPlayTgs()) {
        // 视口内才播放：滚出屏幕暂停（lottie 暂停后不再推进帧，省 CPU/电量）
        Column() {
          TgsStickerView({
            fileId: this.model.stickerFileId,
            tgsPath: this.tgsLocalPath(),
            displaySize: this.stickerDisplaySize(),
            playing: this.stickerTgsInViewport,
            onFailed: (): void => {
              this.stickerTgsFailed = true;
            }
          })
        }
        .onVisibleAreaChange([0.0, 0.5], (isVisible: boolean, ratio: number): void => {
          this.stickerTgsInViewport = isVisible && ratio > 0.2;
        })
      } else if (this.stickerImageSrc().length > 0) {
        Image(this.stickerImageSrc())
          .width(this.stickerDisplaySize())
          .height(this.stickerDisplaySize())
          .objectFit(ImageFit.Contain)
          .onClick((): void => {
            this.handleStickerClick();
          })
      } else {
        Stack({ alignContent: Alignment.Center }) {
          Text(this.model.stickerEmoji.length > 0 ? this.model.stickerEmoji : '[贴纸]')
            .fontSize(this.model.stickerEmoji.length > 0 ? 40 : 13)
            .fontColor(ChatUi.TEXT_SECONDARY)
        }
        .width(this.stickerDisplaySize())
        .height(this.stickerDisplaySize())
        .borderRadius(12)
        .backgroundColor(ChatUi.SEARCH_BG)
        .onClick((): void => {
          this.handleStickerClick();
        })
      }
      if (this.model.stickerFormat !== '' && this.model.stickerFormat !== TdType.STICKER_FORMAT_WEBP &&
        !this.shouldPlayTgs()) {
        Text('动效')
          .fontSize(9)
          .fontColor('#FFFFFF')
          .padding({ left: 5, right: 5, top: 2, bottom: 2 })
          .borderRadius(7)
          .backgroundColor('#88000000')
          .margin(4)
      }
    }
  }

  /** TGS 是否走动画渲染：本体已下载、格式为 tgs、且此前没失败过 */
  private shouldPlayTgs(): boolean {
    return !this.stickerTgsFailed &&
      this.model.stickerFormat === TdType.STICKER_FORMAT_TGS &&
      this.model.stickerFileId !== 0 &&
      this.stickerReady;
  }

  /** tgs 本体沙盒路径（压缩包原样，解压由 TgsCache 负责） */
  private tgsLocalPath(): string {
    if (!this.stickerReady) {
      return '';
    }
    return FileDownloadStore.getInstance().getLocalPath(this.model.stickerFileId);
  }

  /** 贴纸当前展示源：本体（仅 webp 可解码，PR19 审计 P0-1）> 缩略图（tgs/webm 占位）> 空 */
  private stickerImageSrc(): string {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (this.model.stickerFormat === TdType.STICKER_FORMAT_WEBP && this.stickerReady) {
      const uri: string = store.getReadyUri(this.model.stickerFileId);
      if (uri.length > 0) {
        return uri;
      }
    }
    if (this.stickerThumbReady) {
      const uri: string = store.getReadyUri(this.model.stickerThumbFileId);
      if (uri.length > 0) {
        return uri;
      }
    }
    return '';
  }

  /** 贴纸加载失败重拉（点击兜底，沿图片 FAILED 补救思路；本体仅 webp 可拉） */
  private handleStickerClick(): void {
    if (this.selectionMode) {
      return;
    }
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (this.stickerImageSrc().length > 0) {
      return;
    }
    const tgsOrWebp: boolean = this.model.stickerFormat === TdType.STICKER_FORMAT_WEBP ||
      this.model.stickerFormat === TdType.STICKER_FORMAT_TGS;
    if (tgsOrWebp && this.model.stickerFileId !== 0 &&
      store.isFailed(this.model.stickerFileId) && !store.isActive(this.model.stickerFileId)) {
      store.downloadFile(this.model.stickerFileId, DownloadPriority.USER_ACTION, 0, 0);
      return;
    }
    if (this.model.stickerThumbFileId !== 0 && store.isFailed(this.model.stickerThumbFileId) &&
      !store.isActive(this.model.stickerThumbFileId)) {
      store.downloadFile(this.model.stickerThumbFileId, DownloadPriority.USER_ACTION, 0, 0);
    }
  }

  /** 动图展示尺寸：clamp 240x320（沿媒体气泡上限，宽高比保持） */
  private animDisplayWidth(): number {
    return Math.min(240, Math.max(120, this.model.animWidth > 0 ? this.model.animWidth / 2 : 240));
  }

  private animDisplayHeight(): number {
    const aspect: number = this.model.animWidth > 0 && this.model.animHeight > 0 ?
      this.model.animHeight / this.model.animWidth : 1;
    return Math.min(320, Math.max(120, Math.round(this.animDisplayWidth() * aspect)));
  }

  /**
   * GIF/动图气泡：image/gif 下载完成 Image 直渲自动播放（ArkUI 原生 GIF 解码）；
   * 其余（video/mp4 十or 等）缩略图 + 播放按钮 → 下载完成拉起 VideoPlayCover。
   */
  @Builder
  animationBubble() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
      if (this.animImageSrc().length > 0) {
        Image(this.animImageSrc())
          .width(this.animDisplayWidth())
          .height(this.animDisplayHeight())
          .objectFit(ImageFit.Cover)
          .borderRadius(12)
          .clip(true)
          .onClick((): void => {
            this.handleAnimClick();
          })
      } else {
        Stack({ alignContent: Alignment.Center }) {
          Text('[动图]')
            .fontSize(13)
            .fontColor(ChatUi.TEXT_SECONDARY)
        }
        .width(this.animDisplayWidth())
        .height(this.animDisplayHeight())
        .borderRadius(12)
        .backgroundColor(ChatUi.SEARCH_BG)
        .onClick((): void => {
          this.handleAnimClick();
        })
      }

      // 非 GIF（需播放器）或 GIF 未就绪时：播放按钮覆盖（GIF 已就绪直渲不显示按钮）
      if (!(this.model.animIsGif && this.animReady)) {
        Stack({ alignContent: Alignment.Center }) {
          Circle({ width: 42, height: 42 })
            .fill('#66000000')
          PlayIcon({ iconSize: 16, iconColor: '#FFFFFF' })
        }
        .width(42)
        .height(42)
        .onClick((): void => {
          this.handleAnimClick();
        })
      }
      }

      // caption（PR19 审计 P1-1：媒体气泡均应渲染 caption）
      if (this.model.caption.length > 0) {
        Column() {
          this.richBody(this.model.captionSegments, this.model.caption, 16, 21)
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 4, left: 4, right: 4 })
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  /** 动图当前展示源：GIF 本体 > 缩略图 > minithumbnail > 空 */
  private animImageSrc(): string {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (this.model.animIsGif && this.animReady) {
      const uri: string = store.getReadyUri(this.model.animFileId);
      if (uri.length > 0) {
        return uri;
      }
    }
    if (this.animThumbReady) {
      const uri: string = store.getReadyUri(this.model.animThumbFileId);
      if (uri.length > 0) {
        return uri;
      }
    }
    return this.model.animMini.length > 0 ? `data:image/jpeg;base64,${this.model.animMini}` : '';
  }

  private handleAnimClick(): void {
    if (this.selectionMode) {
      return;
    }
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.animFileId;
    if (fileId === 0) {
      return;
    }
    if (store.isReady(fileId)) {
      if (this.model.animIsGif) {
        return; // GIF 已在播（Image 直渲），无进一步动作
      }
      this.onVideoOpen(store.getLocalPath(fileId), this.model.animFileName.length > 0 ? this.model.animFileName : '动图');
      return;
    }
    if (!store.isActive(fileId) || store.isFailed(fileId)) {
      store.downloadFile(fileId, DownloadPriority.USER_ACTION, 0, 0);
    }
    this.animRequested = true;
  }

  private onAnimFileChanged(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    this.animReady = store.isReady(this.model.animFileId);
    if (this.animReady && this.animRequested) {
      this.animRequested = false;
      if (!this.model.animIsGif) {
        this.onVideoOpen(store.getLocalPath(this.model.animFileId),
          this.model.animFileName.length > 0 ? this.model.animFileName : '动图');
      }
      // GIF：animReady 置位后 animImageSrc 切本体，自动播放（无需动作）
    }
  }

  // ---------------- 文件气泡（经典底色 + 文件行） ----------------

  @Builder
  documentBubble() {
    Column() {
      Row({ space: 10 }) {
        // 文件图标（自绘：圆角方块 + 文本行笔画，沿导航条/时钟的免 emoji 风格）
        Column({ space: 3 }) {
          Row({ space: 2 }) {
            Rect({ width: 12, height: 2 }).fill(this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.TEXT_PRIMARY)
            Rect({ width: 4, height: 2 }).fill(this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.TEXT_PRIMARY)
          }
          Rect({ width: 18, height: 2 }).fill(this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.TEXT_PRIMARY)
          Rect({ width: 14, height: 2 }).fill(this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.TEXT_PRIMARY)
        }
        .width(42)
        .height(42)
        .borderRadius(10)
        .backgroundColor(this.model.isOutgoing ? '#4DFFFFFF' : ChatUi.SEARCH_BG)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)

        Column({ space: 2 }) {
          Text(this.docDisplayName())
            .fontSize(14)
            .fontColor(this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.docStatusText())
            .fontSize(11)
            .fontColor(this.docState === DocActionState.FAILED ? ChatUi.BUBBLE_ERROR :
              (this.model.isOutgoing ? ChatUi.SERVICE_TEXT_OUT : ChatUi.TEXT_SECONDARY))
            .maxLines(1)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        // 动作位：下载图标 / 进度 / 完成勾
        Text(this.docActionMark())
          .fontSize(16)
          .fontColor(this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.ACCENT)
          .width(30)
          .height(30)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.model.caption.length > 0) {
        Column() {
          this.richBody(this.model.captionSegments, this.model.caption, 16, 21)
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 4 })
      }

      if (this.model.reactionEmojis.length > 0) {
        this.reactionChipsRow()
      }
      if (!this.model.groupedWithNext || this.model.sendState === BubbleSendState.FAILED) {
        Row({ space: 4 }) {
        if (this.model.sendState === BubbleSendState.FAILED) {
          Text(this.model.errorText.length > 0 ? this.model.errorText : '发送失败')
            .fontSize(10)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '60%' })
            .fontColor(ChatUi.BUBBLE_ERROR)
        }
        if (this.model.edited) {
          Text('已编辑')
            .fontSize(12)
            .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
        }
        Text(this.model.timeText)
          .fontSize(12)
          .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
        this.stateMark()
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
      .margin({ top: 2 })
      }
    }
    // tdesktop chat.style：msgMaxWidth 430 / msgPadding margins(11,8,11,8)
    .constraintSize({ maxWidth: MSG_MAX_WIDTH })
    .padding({ left: 11, right: 11, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    // UI 打磨：outgoing 垂直渐变蓝（覆盖底色）；incoming 发丝描边提层次
    .border(this.bubbleBorder())
    .onClick((): void => {
      if (this.consumeLinkClick()) {
        return; // 链接切片点击已消费（见 linkClickConsumed 注释）
      }
      this.handleDocumentClick();
    })
  }

  // ---------------- 圆形视频（F09） ----------------

  /**
   * 内联键盘（F12）：机器人消息下方的按钮组。
   * 官方 tdesktop 形态：与气泡同侧对齐（incoming 让出头像位）；每行按钮等分宽度，
   * 深色半透明底 + 强调色文字，行/列 4vp 间隙，圆角 8，高 36。
   *
   * 宽度：官方跟随消息宽度；ArkUI 里拿不到父级可用宽度，用「最大列数 × 120 + 间隙」
   * 估算并 clamp 到 [160, MSG_MAX_WIDTH]（单列短按钮不至于铺满整屏）。
   */
  @Builder
  inlineKeyboard() {
    Row() {
      Column({ space: 4 }) {
        ForEach(this.keyboardRows(), (line: Array<BotButton>, rowIndex: number) => {
          Row({ space: 4 }) {
            ForEach(line, (button: BotButton, colIndex: number) => {
              Text(button.text)
                .fontSize(14)
                .fontColor(ChatUi.ACCENT)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textAlign(TextAlign.Center)
                .height(36)
                .layoutWeight(1)
                .padding({ left: 8, right: 8 })
                .borderRadius(8)
                .backgroundColor('#1FFFFFFF')
                .onClick((): void => {
                  if (this.selectionMode) {
                    return;
                  }
                  this.onBotButton(this.model.messageId, button);
                })
            }, (button: BotButton, colIndex: number) => `${rowIndex}_${colIndex}_${button.text}`)
          }
          .width('100%')
        }, (line: Array<BotButton>, rowIndex: number) => `row_${rowIndex}_${line.length}`)
      }
      .width(this.keyboardWidth())
      .alignItems(HorizontalAlign.Start)
      .padding(this.model.isOutgoing ? { right: 16 } : { left: 59, right: 16 })
    }
    .width('100%')
    .justifyContent(this.model.isOutgoing ? FlexAlign.End : FlexAlign.Start)
    .margin({ top: 4 })
  }

  private keyboardWidth(): number {
    const keyboard: InlineKeyboardModel | null = this.model.botKeyboard;
    if (keyboard === null) {
      return 160;
    }
    let cols: number = 1;
    for (let i = 0; i < keyboard.rows.length; i++) {
      const n: number = keyboard.rows[i].length;
      if (n > cols) {
        cols = n;
      }
    }
    const width: number = cols * 120 + (cols - 1) * 4;
    return width < 160 ? 160 : (width > MSG_MAX_WIDTH ? MSG_MAX_WIDTH : width);
  }

  private keyboardRows(): Array<Array<BotButton>> {
    const keyboard: InlineKeyboardModel | null = this.model.botKeyboard;
    return keyboard === null ? [] : keyboard.rows;
  }

  /**
   * 媒体占位气泡（投影失败的媒体）：
   * 发送失败/未完成时文件 id 常为 0，模型投影会返回 null；此前的实现直接掉进
   * textBubble() 兜底，显示「[暂不支持的消息类型]」——用户看不出自己发的是什么。
   * 这里保留媒体形态（灰底方块／圆形 + 类型占位文案）+ 失败原因 + 重试。
   */
  @Builder
  mediaPlaceholderBubble() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        if (this.model.mediaPlaceholderCircle) {
          Circle({ width: NOTE_SIZE, height: NOTE_SIZE })
            .fill(ChatUi.SEARCH_BG)
        } else {
          Column()
            .width(this.placeholderWidth())
            .height(this.placeholderHeight())
            .borderRadius(10)
            .backgroundColor(ChatUi.SEARCH_BG)
        }
        Text(this.model.placeholder)
          .fontSize(13)
          .fontColor(ChatUi.TEXT_SECONDARY)
      }
      .width(this.model.mediaPlaceholderCircle ? NOTE_SIZE : this.placeholderWidth())
      .height(this.model.mediaPlaceholderCircle ? NOTE_SIZE : this.placeholderHeight())

      Row({ space: 4 }) {
        if (this.model.sendState === BubbleSendState.FAILED) {
          Text(this.model.errorText.length > 0 ? this.model.errorText : '发送失败')
            .fontSize(10)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 200 })
            .fontColor(ChatUi.BUBBLE_ERROR)
        }
        Text(this.model.timeText)
          .fontSize(12)
          .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
        this.stateMark()
      }
      .margin({ top: 4 })
    }
    // 不写 width('100%')：会让气泡撑到父级最大宽度（实测 860vp，远超 MSG_MAX_WIDTH），
    // 由 alignItems 决定占位块与状态行的左右对齐即可
    .alignItems(this.model.isOutgoing ? HorizontalAlign.End : HorizontalAlign.Start)
    // 与其它气泡一致的容器样式（底色/圆角/内距/描边/宽度上限）
    .constraintSize({ maxWidth: MSG_MAX_WIDTH })
    .padding({ left: 11, right: 11, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    .border(this.bubbleBorder())
    .onClick((): void => {
      if (this.selectionMode) {
        return;
      }
      if (this.model.sendState === BubbleSendState.FAILED && this.model.canRetry) {
        this.onRetry(this.model.messageId);
      }
    })
  }

  private placeholderWidth(): number {
    const kind: string = this.model.mediaKind;
    if (kind === MediaKind.DOCUMENT || kind === MediaKind.VOICE || kind === MediaKind.AUDIO) {
      return 240;
    }
    if (kind === MediaKind.STICKER) {
      return 160;
    }
    return 220;
  }

  private placeholderHeight(): number {
    const kind: string = this.model.mediaKind;
    if (kind === MediaKind.DOCUMENT || kind === MediaKind.VOICE || kind === MediaKind.AUDIO) {
      return 56;
    }
    if (kind === MediaKind.STICKER) {
      return 160;
    }
    return 150;
  }

  /**
   * 圆形视频气泡：圆裁剪封面 + 居中播放钮 + 时长角标。
   * 官方为圆形内联播放（外圈环形进度）；本项目点击拉起全屏播放器（见 F09 文档偏差）。
   */
  @Builder
  videoNoteBubble() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        if (this.noteSrc().length > 0) {
          Image(this.noteSrc())
            .objectFit(ImageFit.Cover)
            .width(NOTE_SIZE)
            .height(NOTE_SIZE)
            .borderRadius(NOTE_SIZE / 2)
            .clip(true)
            .interpolation(ImageInterpolation.High)
        } else {
          Column()
            .width(NOTE_SIZE)
            .height(NOTE_SIZE)
            .borderRadius(NOTE_SIZE / 2)
            .backgroundColor(ChatUi.SEARCH_BG)
        }
        // 播放钮（下载中显示进度胶囊）
        if (this.noteProgressText().length > 0) {
          Text(this.noteProgressText())
            .fontSize(11)
            .fontColor('#FFFFFF')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(9)
            .backgroundColor('#88000000')
        } else {
          Stack({ alignContent: Alignment.Center }) {
            Circle({ width: 46, height: 46 })
              .fill('#4D000000')
            PlayIcon({ iconSize: 18, iconColor: '#FFFFFF' })
          }
          .width(46)
          .height(46)
        }
        // 时长角标（圆内左下角，对齐官方 tdesktop）
        if (this.model.videoNote !== null && (this.model.videoNote as VideoNoteModel).durationText.length > 0) {
          Text((this.model.videoNote as VideoNoteModel).durationText)
            .fontSize(11)
            .fontColor('#FFFFFF')
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(7)
            .backgroundColor('#54000000')
            .position({ x: 16, y: NOTE_SIZE - 38 })
        }
      }
      .width(NOTE_SIZE)
      .height(NOTE_SIZE)

      // 时间/状态（圆下）
      Row({ space: 4 }) {
        Text(this.model.timeText)
          .fontSize(12)
          .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
        if (this.model.isOutgoing) {
          this.stateMark()
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .margin({ top: 3 })
    }
    .width(NOTE_SIZE)
    .alignItems(HorizontalAlign.Start)
    .onClick((): void => {
      this.handleVideoNoteClick();
    })
  }

  /** 圆形视频封面源：缩略图就绪 > minithumbnail > 空（灰底） */
  private noteSrc(): string {
    if (this.videoNoteTick < 0) {
      return '';
    }
    if (this.model.videoNote === null) {
      return '';
    }
    const note: VideoNoteModel = this.model.videoNote as VideoNoteModel;
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (note.thumbFileId !== 0 && store.isReady(note.thumbFileId)) {
      return store.getReadyUri(note.thumbFileId);
    }
    return note.mini;
  }

  private noteProgressText(): string {
    if (this.model.videoNote === null) {
      return '';
    }
    const note: VideoNoteModel = this.model.videoNote as VideoNoteModel;
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (note.thumbFileId === 0 || store.isReady(note.thumbFileId)) {
      return '';
    }
    const progress: number = store.getProgress(note.thumbFileId);
    return progress > 0 && progress < 100 ? `${progress}%` : '';
  }

  /** 点击圆形视频：本体就绪 → 全屏播放；否则高优先下载并提示 */
  private handleVideoNoteClick(): void {
    if (this.model.videoNote === null) {
      return;
    }
    const note: VideoNoteModel = this.model.videoNote as VideoNoteModel;
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (store.isReady(note.fileId)) {
      this.onVideoOpen(store.getLocalPath(note.fileId), '圆形视频');
      return;
    }
    if (note.fileId !== 0) {
      store.downloadFile(note.fileId, DownloadPriority.USER_ACTION, 0, 0);
      this.getUIContext().getPromptAction().showToast({ message: '视频下载中…', duration: 1500 });
    }
  }

  // ---------------- 相册拼图（F08） ----------------

  @Builder
  albumBubble() {
    Column() {
      // 拼图区（官方 grouped_layout：2 左右 / 3 左大右两小 / 4 两行两列 / 5+ 三列）
      Stack() {
        ForEach(albumCells(this.model.albumItems.length), (cell: AlbumCell): void => {
          this.albumCellView(cell)
        }, (cell: AlbumCell) => `cell_${cell.index}`)
      }
      .width(ALBUM_WIDTH)
      .height(ALBUM_HEIGHT)
      .borderRadius(6)
      .clip(true)

      // 时间/状态行（官方相册整体一条时间，始终显示）
      this.bubbleTimeRow()
    }
    .width(ALBUM_WIDTH + 22)
    .padding({ left: 11, right: 11, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    .border(this.bubbleBorder())
    .alignItems(HorizontalAlign.Start)
  }

  /** 单格：图片/视频封面 + 视频播放角标 + 「+N」覆盖（超出显示上限时） */
  @Builder
  albumCellView(cell: AlbumCell) {
    Stack() {
      if (cell.index < this.model.albumItems.length) {
        if (this.albumItemUri(cell.index).length > 0) {
          Image(this.albumItemUri(cell.index))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .interpolation(ImageInterpolation.High)
        } else {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(ChatUi.POLL_BAR)
        }
        // 视频项：居中播放角标
        if ((this.model.albumItems[cell.index] as AlbumItem).kind === 'video') {
          Column() {
            Stack() {
              Circle()
                .width(34)
                .height(34)
                .fill('#99000000')
              PlayIcon({ iconSize: 16, iconColor: '#FFFFFF' })
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }
        // 5+ 时最后一格显示「+N」
        if (cell.index === 8 && this.model.albumItems.length > 9) {
          Column() {
            Text(`+${this.model.albumItems.length - 9}`)
              .fontSize(20)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#99000000')
        }
      }
    }
    .position({ x: `${cell.x * 100}%`, y: `${cell.y * 100}%` })
    .width(`${cell.w * 100}%`)
    .height(`${cell.h * 100}%`)
    .padding(1)
    .onClick((): void => {
      this.onAlbumItemTap(cell.index);
    })
  }

  /** 相册第 index 项：图片进查看器、视频拉起播放器 */
  private onAlbumItemTap(index: number): void {
    if (index >= this.model.albumItems.length) {
      return;
    }
    const item: AlbumItem = this.model.albumItems[index];
    if (item.kind === 'video') {
      const store: FileDownloadStore = FileDownloadStore.getInstance();
      if (store.isReady(item.videoFileId)) {
        this.onVideoOpen(store.getLocalPath(item.videoFileId), '');
      } else if (item.videoFileId !== 0) {
        store.downloadFile(item.videoFileId, DownloadPriority.USER_ACTION, 0, 0);
        this.getUIContext().getPromptAction().showToast({ message: '视频下载中…', duration: 1500 });
      }
      return;
    }
    this.onPhotoOpen(item.messageId);
  }

  /** 相册第 index 项当前可渲染的 URI（下载完成才有；否则空串走灰底占位） */
  private albumItemUri(index: number): string {
    // 依赖 albumTick（下载完成/失败回调自增）：哨兵读取让 build 闭包收集该状态（同 noteSrc 手法），
    // 否则 Image(albumItemUri()) 无状态依赖，下载完成后相册格不重绘（2026-12-21 修复）
    if (this.albumTick < 0) {
      return '';
    }
    if (index >= this.model.albumItems.length) {
      return '';
    }
    const fileId: number = this.model.albumItems[index].fileId;
    if (fileId === 0 || !FileDownloadStore.getInstance().isReady(fileId)) {
      return '';
    }
    return FileDownloadStore.getInstance().getReadyUri(fileId);
  }

  // ---------------- 网页预览卡片（F07） ----------------

  @Builder
  webPageCard() {
    if (this.model.webPage !== null) {
      Column() {
        if ((this.model.webPage as WebPageModel).largeLayout()) {
          // 大图模式：满宽图在上，文字在下（官方 show_large_media）
          if (this.webImageReady) {
            Image(this.webImageUri)
              .width(WEB_CARD_WIDTH)
              .height(WEB_CARD_BIG_HEIGHT)
              .objectFit(ImageFit.Cover)
              .borderRadius({ topLeft: 4, topRight: 4 })
              .interpolation(ImageInterpolation.High)
          }
          this.webPageTextBlock()
        } else {
          // 小图模式：文字块在左、缩略图在右（官方 inner.left()+paintw-pw，webPagePhotoDelta 8）
          Row({ space: 8 }) {
            Column() {
              this.webPageTextBlock()
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            if ((this.model.webPage as WebPageModel).thumbFileId !== 0) {
              if (this.webImageReady) {
                Image(this.webImageUri)
                  .width(WEB_CARD_THUMB)
                  .height(WEB_CARD_THUMB)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(4)
                  .interpolation(ImageInterpolation.High)
              } else {
                Column()
                  .width(WEB_CARD_THUMB)
                  .height(WEB_CARD_THUMB)
                  .borderRadius(4)
                  .backgroundColor(ChatUi.POLL_BAR)
              }
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        }
      }
      // 固定卡片宽度：ArkTS 里百分比宽在未定宽气泡内会膨胀到窗口宽（F05/F06 同坑）
      .width(WEB_CARD_WIDTH)
      .padding({ top: 5 })
      .onClick((): void => {
        const url: string = (this.model.webPage as WebPageModel).url;
        if (url.length > 0) {
          this.openExternalLink(url);
        }
      })
    }
  }

  /** 预览文字块：站点名（13 灰）+ 标题（14 semibold，2 行）+ 描述（13，3 行） */
  @Builder
  webPageTextBlock() {
    Column() {
      if ((this.model.webPage as WebPageModel).hostText().length > 0) {
        // 官方站点名统一大写（Ui::Text::Upper）
        Text((this.model.webPage as WebPageModel).hostText().toUpperCase())
          .fontSize(13)
          .fontColor(this.model.isOutgoing ? ChatUi.LINK_OUT : ChatUi.LINK_IN)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if ((this.model.webPage as WebPageModel).title.length > 0) {
        Text((this.model.webPage as WebPageModel).title)
          .fontSize(14)
          .lineHeight(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ top: 1 })
      }
      if ((this.model.webPage as WebPageModel).description.length > 0) {
        Text((this.model.webPage as WebPageModel).description)
          .fontSize(13)
          .lineHeight(17)
          .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ top: 2 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // ---------------- 位置 / 联系人气泡（F06） ----------------

  /**
   * 位置卡片：官方为地图瓦片 + 图钉；无地图 SDK 时按官方「加载中」态渲染
   * ——灰底方块（minPhotoSize 级别）+ 中心图钉 + 下方场地名/地址（或坐标）。
   * 点击：复制坐标到剪贴板（无地图可跳转）。
   */
  @Builder
  locationBubble() {
    Column() {
      if (this.model.location !== null) {
        Column() {
          Stack() {
            // 底图占位（灰底；有静态图时被下方 Image 覆盖）
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor(ChatUi.POLL_BAR)
            if (this.mapPath.length > 0) {
              Image(`file://${this.mapPath}`)
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Cover)
                .interpolation(ImageInterpolation.High)
            } else {
              // 无静态图（未配置 Key / 拉取失败）：中心定位点示意
              Column() {
                Stack() {
                  Circle()
                    .width(18)
                    .height(18)
                    .fill('#E4574C')
                  Circle()
                    .width(6)
                    .height(6)
                    .fill(Color.White)
                }
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
            }
            // 版权角标（仅静态图时；高德底图合规要求）
            if (this.mapPath.length > 0) {
              Row() {
                Text('© 高德地图')
                  .fontSize(10)
                  .fontColor('#B9C6D3')
                  .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                  .backgroundColor('#99000000')
              }
              .width('100%')
              .height('100%')
              .alignItems(VerticalAlign.Bottom)
              .justifyContent(FlexAlign.End)
            }
          }
          .width('100%')
          .height(150)
          .borderRadius(6)
          .clip(true)
          .onAppear((): void => {
            this.loadStaticMap();
          })

          // 场地名 / 坐标 + 地址（官方 venue 标题 webPageTitle 14、描述 webPageDescription 13）
          Text((this.model.location as LocationModel).titleText())
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .padding({ top: 5 })
          if ((this.model.location as LocationModel).subtitleText().length > 0) {
            Text((this.model.location as LocationModel).subtitleText())
              .fontSize(13)
              .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .padding({ top: 2 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .onClick((): void => {
          this.copyPlaceText((this.model.location as LocationModel).coordinatesText());
        })
      }
      if (!this.model.groupedWithNext) {
        this.bubbleTimeRow()
      }
    }
    .width(300)
    .padding({ left: 11, right: 11, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    .border(this.bubbleBorder())
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * 联系人卡片：官方 history_view_contact.cpp —— 头像 42 + 名字/电话两行 +
   * 底部按钮行（36 高、上下 1px 描边、semibold 大写链接）。
   * 点击头像/名字区：复制号码（无「发消息」跳转所需私聊 id，见 F06 文档偏差）。
   */
  @Builder
  contactBubble() {
    Column() {
      if (this.model.contact !== null) {
        Row({ space: 10 }) {
          Text((this.model.contact as ContactModel).initial())
            .width(42)
            .height(42)
            .borderRadius(21)
            .backgroundColor(ChatUi.ACCENT)
            .textAlign(TextAlign.Center)
            .fontSize(18)
            .fontColor(Color.White)
          Column({ space: 2 }) {
            Text((this.model.contact as ContactModel).displayName())
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text((this.model.contact as ContactModel).phoneNumber)
              .fontSize(13)
              .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .onClick((): void => {
          this.copyPlaceText((this.model.contact as ContactModel).phoneNumber);
        })
        // 底部按钮行（官方 historyPageButtonHeight 36 / 上下 1px 描边）
        Row() {
          Text('复制号码')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.ACCENT)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.copyPlaceText((this.model.contact as ContactModel).phoneNumber);
            })
        }
        .width('100%')
        .height(36)
        .margin({ top: 8 })
        .border({ width: { top: 1, bottom: 1 }, color: ChatUi.DIVIDER })
      }
      if (!this.model.groupedWithNext) {
        this.bubbleTimeRow()
      }
    }
    .width(280)
    .padding({ left: 11, right: 11, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    .border(this.bubbleBorder())
    .alignItems(HorizontalAlign.Start)
  }

  /** 气泡内时间行（位置/联系人共用，语义同文本气泡组尾） */
  @Builder
  bubbleTimeRow() {
    Row({ space: 4 }) {
      if (this.model.edited) {
        Text('已编辑')
          .fontSize(12)
          .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
      }
      Text(this.model.timeText)
        .fontSize(12)
        .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
      if (this.model.isOutgoing) {
        this.stateMark()
      }
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
    .padding({ top: 3 })
  }

  /** 拉静态地图（仅配置了高德 Key 时；失败保持空串 → 灰底卡片） */
  private loadStaticMap(): void {
    const location: LocationModel | null = this.model.location;
    if (location === null || this.mapPath.length > 0) {
      return;
    }
    // 卡片 278×150 vp；高德 size 按像素计，取 2× 固定值（配合 scale=2 出清晰图，均在 1024 上限内）
    const widthPx: number = 556;
    const heightPx: number = 300;
    StaticMapProvider.imagePath(location.latitude, location.longitude, widthPx, heightPx)
      .then((path: string): void => {
        if (path.length > 0) {
          this.mapPath = path;
        }
      })
      .catch((): void => {
      });
  }

  /** 复制文本到剪贴板（位置坐标 / 联系人号码）；无对等交互可做时的最小可用动作 */
  private copyPlaceText(text: string): void {
    if (text.length === 0) {
      return;
    }
    const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      this.getUIContext().getPromptAction().showToast({ message: '已复制', duration: 1500 });
    }).catch((err: Error): void => {
      hilog.warn(0x0012, 'MessageBubble', 'copyPlaceText failed: %{public}s', err.message);
    });
  }

  // ---------------- 投票气泡（F05） ----------------

  @Builder
  pollBubble() {
    Column() {
      if (this.model.poll !== null) {
        PollView({
          poll: this.model.poll as PollModel,
          isOutgoing: this.model.isOutgoing,
          onVote: (optionIds: Array<number>): void => {
            this.onPollVote(this.model.messageId, this.model.poll as PollModel, optionIds);
          }
        })
      }
      // 时间/状态行（与文本气泡一致：组尾显示）
      if (!this.model.groupedWithNext || this.model.sendState === BubbleSendState.FAILED) {
        Row({ space: 4 }) {
          Text(this.model.timeText)
            .fontSize(12)
            .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ top: 2 })
      }
    }
    // 投票气泡定宽 330vp（官方 msgMaxWidth 上限内；ArkTS 无文本实测宽度，
    // 若用百分比会塌成 0 或溢出窗口，故取接近官方观感的固定宽）
    .width(330)
    .padding({ left: 11, right: 11, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    .border(this.bubbleBorder())
    .alignItems(HorizontalAlign.Start)
  }

  // ---------------- 文本 / 占位气泡（原路径） ----------------

  /** 收集本消息正文/标题里的自定义表情 id 并确保有图 */
  private ensureCustomEmoji(): void {
    const ids: Array<number> = [];
    for (const segment of this.model.segments) {
      if (segment.emojiId !== 0) {
        ids.push(segment.emojiId);
      }
    }
    for (const segment of this.model.captionSegments) {
      if (segment.emojiId !== 0) {
        ids.push(segment.emojiId);
      }
    }
    if (ids.length > 0) {
      CustomEmojiStore.getInstance().ensure(ids);
    }
  }

  /** 正文是否与时间同行：单行且留出时间位仍放得下（量测缓存，避免每帧测量） */
  private textInlineCacheKey: string = '';
  private textInlineCacheValue: boolean = false;

  private textInline(): boolean {
    // F37：引用块消息一律堆叠布局（块级引用与同行时间并排会互相挤压）
    if (this.hasBlockQuote(this.model.segments)) {
      return false;
    }
    const text: string = this.model.text;
    // 键要能区分"同长度的不同文本"（编辑后长度可能不变）：带上首末字符
    const head: number = text.charCodeAt(0);
    const tail: number = text.charCodeAt(text.length - 1);
    const key: string = `${text.length}_${head}_${tail}_${this.model.timeText}_${this.model.edited}`;
    if (key === this.textInlineCacheKey) {
      return this.textInlineCacheValue;
    }
    let inline: boolean = false;
    // 发送失败要显示错误文案（长度不可控）→ 一律走堆叠分支，避免把时间/错误挤出气泡
    if (this.model.sendState === BubbleSendState.FAILED) {
      this.textInlineCacheKey = key;
      this.textInlineCacheValue = false;
      return false;
    }
    try {
      // 不给 constraintWidth：否则返回的是约束框宽（恒等于约束值），拿不到自然宽
      const size: SizeOptions = this.getUIContext().getMeasureUtils().measureTextSize({
        textContent: text,
        fontSize: 14,
        lineHeight: 18
      });
      const scale: number = this.getUIContext().vp2px(1);
      const ratio: number = scale > 1.5 ? scale : 1;
      const width: number = typeof size.width === 'number' ? size.width / ratio : 0;
      // 时间（含「已编辑」/状态勾）需要的预留宽度
      const reserve: number = this.model.edited ? 120 : 84;
      inline = width > 0 && width + reserve <= TEXT_MAX_WIDTH && text.indexOf('\n') < 0;
    } catch (err) {
      hilog.warn(0x0012, TAG, 'textInline measure failed: %{public}s', `${err}`);
      inline = false;
    }
    this.textInlineCacheKey = key;
    this.textInlineCacheValue = inline;
    return inline;
  }

  @Builder
  textBubble() {
    Column() {
      // tdesktop 语义：短消息时间与正文同行；长消息正文吃满宽度、时间单独一行右对齐
      // （官方是"浮在最后一行"，ArkTS 没有文本行布局信息，退化为整行右对齐——
      //  行宽与官方一致，仅在末行较短时多出一行高度，比"每行都窄 70vp"更接近官方）
      if (this.model.text.length > 0 && !this.textInline()) {
        Column() {
          Column() {
            this.richBody(this.model.segments, this.model.text, 14, 18)
            if (this.model.webPage !== null) {
              this.webPageCard()
            }
          }
          .alignItems(HorizontalAlign.Start)
          .constraintSize({ maxWidth: TEXT_MAX_WIDTH })
          if (!this.model.groupedWithNext || this.model.sendState === BubbleSendState.FAILED) {
            Row({ space: 4 }) {
              if (this.model.sendState === BubbleSendState.FAILED) {
                Text(this.model.errorText.length > 0 ? this.model.errorText : '发送失败')
                  .fontSize(10)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 200 })
                  .fontColor(ChatUi.BUBBLE_ERROR)
              }
              if (this.model.edited) {
                Text('已编辑')
                  .fontSize(12)
                  .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
              }
              Text(this.model.timeText)
                .fontSize(13)
                .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
              this.stateMark()
            }
            .justifyContent(FlexAlign.End)
            .alignItems(VerticalAlign.Center)
            .margin({ top: 2, bottom: -4 })
          }
        }
        .alignItems(HorizontalAlign.End)
      } else {
      Row({ space: 6 }) {
        Column() {
          if (this.model.text.length > 0) {
            this.richBody(this.model.segments, this.model.text, 14, 18)
          } else {
            // 媒体类型占位（语音/动图/贴纸 M5 实装）或未知类型兜底——占位不崩溃
            Text(this.model.placeholder.length > 0 ? this.model.placeholder : '[暂不支持的消息类型]')
              .fontSize(14)
              .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
          }
          // 网页链接预览卡片（F07）：正文下方，正文为空时也单独显示
          if (this.model.webPage !== null) {
            this.webPageCard()
          }
        }
        if (!this.model.groupedWithNext || this.model.sendState === BubbleSendState.FAILED) {
          Row({ space: 4 }) {
            if (this.model.sendState === BubbleSendState.FAILED) {
              Text(this.model.errorText.length > 0 ? this.model.errorText : '发送失败')
                .fontSize(10)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 200 })
                .fontColor(ChatUi.BUBBLE_ERROR)
            }
            if (this.model.edited) {
              Text('已编辑')
                .fontSize(12)
                .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
            }
            Text(this.model.timeText)
              .fontSize(13)
              .fontColor(this.model.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
            this.stateMark()
          }
          .alignItems(VerticalAlign.Center)
          // 官方 meta 下沉语义（float top 0.375rem）：时间悬入底部 padding，略低于正文底
          .margin({ bottom: -4 })
        }
      }
      .alignItems(VerticalAlign.Bottom)
      }
      if (this.model.reactionEmojis.length > 0) {
        this.reactionChipsRow()
      }
    }
    // tdesktop chat.style：msgMaxWidth 430 / msgPadding margins(11,8,11,8)
    .constraintSize({ maxWidth: MSG_MAX_WIDTH })
    .padding({ left: 11, right: 11, top: 8, bottom: 8 })
    .borderRadius(this.groupedRadius())
    .backgroundColor(this.model.isOutgoing ? ChatUi.BUBBLE_OUT : ChatUi.BUBBLE_IN)
    .shadow({
      radius: 2,
      color: this.model.isOutgoing ? ChatUi.BUBBLE_SHADOW_OUT : ChatUi.BUBBLE_SHADOW_IN,
      offsetX: 0,
      offsetY: 2
    })
    // UI 打磨：outgoing 垂直渐变蓝（覆盖底色）；incoming 发丝描边提层次
    .border(this.bubbleBorder())
    .onClick((): void => {
      if (this.consumeLinkClick()) {
        return; // 链接切片点击已消费（见 linkClickConsumed 注释）
      }
      // 失败气泡点击 = 重试（其余点击无动作；长按菜单 M5）
      if (this.selectionMode) {
        return;
      }
      if (this.model.sendState === BubbleSendState.FAILED && this.model.canRetry) {
        this.onRetry(this.model.messageId);
      }
    })
  }

  // ---------------- 富文本渲染（M5：entities → Text 子 Span） ----------------

  /**
   * 富文本/纯文本统一渲染入口：
   * - 无样式（无 entities 或全部为普通切片）→ 单 Text 纯文本（原路径，零开销）；
   * - 有样式 → Text 内 ForEach Span 切片（Span 属性显式全量设置：不依赖父 Text 继承，
   *   基色/装饰按切片样式计算）。
   * Span 仅支持 onClick/onHover 两个通用事件（官方 span.d.ts 声明），链接点击经
   * stopPropagation 阻断冒泡，避免误触气泡级 onClick（图片预览/失败重试）。
   */
  /**
   * F37 富文本总入口：含 blockQuote 时按块边界拆 run（引用段 = 左竖条 + 内嵌文本的块级
   * 容器——Span 无左边框/块级能力），否则单一直走 richInline（布局与原实现零差异）。
   */
  @Builder
  richBody(segments: Array<RichSegment>, plain: string, fontSize: number, lineHeight: number) {
    if (this.hasBlockQuote(segments)) {
      // 注意：本 Column 不设 width('100%')——hug 容器链上 100% 会解析成聊天区全宽，
      // 引用条溢出气泡右缘（F25 bubbleTimeRow 同型坑）；改为子项 hug + maxWidth 收敛
      Column({ space: 4 }) {
        ForEach(this.splitQuoteRuns(segments), (run: QuoteRun) => {
          if (run.quote) {
            Row({ space: 6 }) {
              Column()
                .width(3)
                .borderRadius(2)
                .backgroundColor(ChatUi.ACCENT)
                .alignSelf(ItemAlign.Stretch)
              this.richInline(run.segments, run.plain, fontSize, lineHeight,
                `${this.model.messageId}_${run.absStart}`)
            }
            .alignItems(VerticalAlign.Top)
            .backgroundColor(ChatUi.QUOTE_BG)
            .borderRadius(4)
            .padding({ left: 6, right: 6, top: 3, bottom: 3 })
            .constraintSize({ maxWidth: TEXT_MAX_WIDTH })
          } else {
            this.richInline(run.segments, run.plain, fontSize, lineHeight,
              `${this.model.messageId}_${run.absStart}`)
          }
        }, (run: QuoteRun) => `${run.absStart}_${run.quote}_${run.plain.length}`)
      }
      .alignItems(HorizontalAlign.Start)
    } else {
      this.richInline(segments, plain, fontSize, lineHeight, `${this.model.messageId}_0`)
    }
  }

  /**
   * 行内富文本（引用块内嵌同构复用）：
   * - 无样式（无 entities 或全部为普通切片）→ 单 Text 纯文本（原路径，零开销）；
   * - 有样式 → Text 内 ForEach Span 切片（Span 属性显式全量设置：不依赖父 Text 继承，
   *   基色/装饰按切片样式计算）；F37 spoiler 未揭示切片以同色遮罩 + 微底条呈现，点击揭示。
   * Span 仅支持 onClick/onHover 两个通用事件（官方 span.d.ts 声明），链接点击经
   * stopPropagation 阻断冒泡，避免误触气泡级 onClick（图片预览/失败重试）。
   */
  @Builder
  richInline(segments: Array<RichSegment>, plain: string, fontSize: number, lineHeight: number,
    keyBase: string) {
    if (this.hasRichStyle(segments)) {
      Text() {
        ForEach(segments, (segment: RichSegment, index: number) => {
          if (segment.emojiId !== 0 && CustomEmojiStore.getInstance().imageUri(segment.emojiId).length > 0) {
            // F10：自定义表情——有图就画图（行内图随字号缩放），没图保留原字符
            ImageSpan(CustomEmojiStore.getInstance().imageUri(segment.emojiId))
              .width(Math.round(lineHeight * 1.1))
              .height(Math.round(lineHeight * 1.1))
              .objectFit(ImageFit.Contain)
              .verticalAlign(ImageSpanAlignment.CENTER)
              .borderRadius(2)
          } else {
          Span(segment.text)
            .fontWeight(segment.bold ? FontWeight.Bold : FontWeight.Normal)
            .fontStyle(segment.italic ? FontStyle.Italic : FontStyle.Normal)
            .decoration(this.decorationOf(segment))
            .fontColor(this.spoilerMasked(keyBase, index, segment) ? '#00000000' : this.segmentColorOf(segment))
            .textBackgroundStyle(this.spoilerMasked(keyBase, index, segment) ?
              MessageBubble.spoilerMaskStyle() : MessageBubble.CLEAR_BG)
            // 等宽字体：monospace 不可用时按列表回落 HarmonyOS Sans（fontFamily 官方支持逗号回落）
            .fontFamily(segment.code ? 'monospace, HarmonyOS Sans' : 'HarmonyOS Sans')
            .onClick((): void => {
              if (this.selectionMode) {
                return;
              }
              const spoilerKey: string = this.spoilerKeyOf(keyBase, index);
              if (segment.spoiler && !this.revealedSpoilers.has(spoilerKey)) {
                // F37：点击剧透切片揭示明文（同切片再点 = 已揭示，走链接分支）
                this.revealedSpoilers.add(spoilerKey);
                this.spoilerTick += 1;
                this.linkClickConsumed = true;
                return;
              }
              if (segment.url.length > 0) {
                this.linkClickConsumed = true;
                this.openExternalLink(segment.url);
              }
            })
          }
        }, (segment: RichSegment, index: number) =>
        `${index}_${segment.text.length}_${segment.url.length}_${segment.emojiId}_${this.emojiRev}_${this.spoilerTick}`)
      }
      .fontSize(fontSize)
      .lineHeight(lineHeight)
      .textAlign(TextAlign.Start)
      // F30：气泡文本可选（长按/拖拽选区，600ms 选区菜单优先于 800ms 消息长按菜单——官方规则）。
      // 右键仍走气泡消息菜单（bubbleMenu 内按选区状态分流「复制/翻译片段」，
      // bindSelectionMenu(RIGHT_CLICK) 与消息右键菜单同弹无优先级，实测冲突弃用）
      .copyOption(CopyOptions.LocalDevice)
      .editMenuOptions(this.selectionEditMenu(plain, segments))
      .onTextSelectionChange((start: number, end: number): void => {
        this.selectionStart = start;
        this.selectionEnd = end;
        // F37：捕获选区所属节点上下文（引用块内嵌文本与正文坐标系不同）
        this.selPlain = plain;
        this.selSegments = segments;
      })
      // 接管可选文本的右键触发槽位：不接管时 ArkUI 会先弹系统默认文本右键菜单
      // （文档称默认仅 LONG_PRESS 响应，PC 实测右键也弹）再被气泡菜单顶掉 = 菜单闪现
      .bindSelectionMenu(TextSpanType.TEXT, emptySelectionMenu(), TextResponseType.RIGHT_CLICK)
    } else {
      Text(plain)
        .fontSize(fontSize)
        .lineHeight(lineHeight)
        .fontColor(this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.TEXT_PRIMARY)
        .textAlign(TextAlign.Start)
        .copyOption(CopyOptions.LocalDevice)
        .editMenuOptions(this.selectionEditMenu(plain, segments))
        .onTextSelectionChange((start: number, end: number): void => {
          this.selectionStart = start;
          this.selectionEnd = end;
          this.selPlain = plain;
          this.selSegments = segments;
        })
        .bindSelectionMenu(TextSpanType.TEXT, emptySelectionMenu(), TextResponseType.RIGHT_CLICK)
    }
  }

  // ---------------- 选区翻译（F30） ----------------

  /** 选区菜单「翻译」项 id（同一实例，equals 稳定命中） */
  private readonly translateMenuId: TextMenuItemId = TextMenuItemId.of('translate_selection');
  /** 当前选区范围（onTextSelectionChange 持续跟踪；消息菜单按此分流「复制/翻译片段」） */
  private selectionStart: number = -1;
  private selectionEnd: number = -1;
  /** F37：选区所属文本节点上下文（正文/引用块内嵌文本坐标系不同，由各节点回调捕获） */
  private selPlain: string = '';
  private selSegments: Array<RichSegment> = new Array<RichSegment>();
  /** F37：剧透揭示态（key = 消息id:切片绝对起点；Set 变更靠 spoilerTick 驱动重建） */
  @State spoilerTick: number = 0;
  private readonly revealedSpoilers: Set<string> = new Set<string>();

  /**
   * 选区菜单工厂：保留系统复制/全选默认样式与触发条件（官方语义），追加「翻译」项。
   * onMenuItemClick 的 range 为选区 UTF-16 索引（TextRange）。
   */
  private selectionEditMenu(plain: string, segments: Array<RichSegment>): EditMenuOptions {
    return {
      onCreateMenu: (menuItems: Array<TextMenuItem>): Array<TextMenuItem> => {
        const item: TextMenuItem = { content: '翻译', id: this.translateMenuId };
        menuItems.push(item);
        return menuItems;
      },
      onMenuItemClick: (menuItem: TextMenuItem, range: TextRange): boolean => {
        if (!menuItem.id.equals(this.translateMenuId)) {
          return false; // 系统项走系统默认逻辑
        }
        const text: string = this.selectionTextOf(plain, segments, range);
        if (text.length > 0) {
          this.onTranslateSelection(text);
        }
        return true; // 拦截系统逻辑
      }
    };
  }

  /** 选区 [start,end) → 可译文本：纯文本直接截取；富文本按非表情 Span 拼接串映射（表情位丢弃） */
  private selectionTextOf(plain: string, segments: Array<RichSegment>, range: TextRange): string {
    const start: number = range.start !== undefined ? range.start : 0;
    const end: number = range.end !== undefined ? range.end : 0;
    if (end <= start) {
      return '';
    }
    if (!this.hasRichStyle(segments)) {
      return plain.substring(start, Math.min(end, plain.length)).trim();
    }
    let result: string = '';
    let offset: number = 0;
    for (const segment of segments) {
      if (segment.emojiId !== 0) {
        continue; // 表情切片在选区拼接串中无文本位
      }
      const segEnd: number = offset + segment.text.length;
      const from: number = Math.max(start, offset);
      const to: number = Math.min(end, segEnd);
      if (to > from) {
        result += segment.text.substring(from - offset, to - offset);
      }
      offset = segEnd;
    }
    return result.trim();
  }

  /** 当前选区文本（选区菜单动作取用；-1 = 尚无有效选区） */
  private currentSelectionText(plain: string, segments: Array<RichSegment>): string {
    if (this.selectionStart < 0 || this.selectionEnd <= this.selectionStart) {
      return '';
    }
    const range: TextRange = { start: this.selectionStart, end: this.selectionEnd };
    return this.selectionTextOf(plain, segments, range);
  }

  /** 选区上下文是否有效（bubbleMenu 分流判定：有真实选中文字才显示「复制/翻译片段」） */
  private selectionActive(): boolean {
    return this.currentSelectionText(this.selPlain, this.selSegments).length > 0;
  }

  /** 复制当前选区（消息菜单「复制片段」动作） */
  private copySelection(): void {
    const text: string = this.currentSelectionText(this.selPlain, this.selSegments);
    if (text.length === 0) {
      return;
    }
    const data: pasteboard.PasteData =
      pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).catch((): void => {
    });
  }

  /**
   * 链接切片点击消费标记：ClickEvent 无 stopPropagation（官方 d.ts：仅 Touch/Hover 支持），
   * 利用点击冒泡「子（Span）先、父（气泡）后」的顺序——Span 命中置位，气泡 onClick 首行检查并复位
   */
  private linkClickConsumed: boolean = false;

  /** F37：剧透遮罩底样式（windowFg 低透明条，主题 token 取值；radius 必须 0——
   *  文本整形会把 CJK 切成多个视觉 run，各 run 独立圆角底会在圆角处露缝断裂） */
  private static spoilerMaskStyle(): TextBackgroundStyle {
    const style: TextBackgroundStyle = { color: ChatUi.SPOILER_BG, radius: 0 };
    return style;
  }

  /** F37：无背景样式（透明 = 不渲染背景，官方语义） */
  private static readonly CLEAR_BG: TextBackgroundStyle = { color: '#00000000', radius: 0 };

  /** F37：剧透切片 key（消息id + 节点基址 + 子集索引，跨正文/引用块唯一） */
  private spoilerKeyOf(keyBase: string, index: number): string {
    return `${keyBase}_${index}`;
  }

  /** F37：切片当前是否处于遮罩态（未揭示的 spoiler） */
  private spoilerMasked(keyBase: string, index: number, segment: RichSegment): boolean {
    return segment.spoiler && !this.revealedSpoilers.has(this.spoilerKeyOf(keyBase, index));
  }

  /** 链接切片点击是否已消费（取用即复位；冒泡顺序保证 Span 先于气泡 onClick 置位） */
  private consumeLinkClick(): boolean {
    const consumed: boolean = this.linkClickConsumed;
    this.linkClickConsumed = false;
    return consumed;
  }

  /** 存在任一样式切片（决定走 Span 分支还是纯 Text 分支） */
  private hasRichStyle(segments: Array<RichSegment>): boolean {
    for (const segment of segments) {
      if (!segment.isPlain()) {
        return true;
      }
    }
    return false;
  }

  /** F37：是否存在引用块切片（决定块级拆分渲染） */
  private hasBlockQuote(segments: Array<RichSegment>): boolean {
    for (const segment of segments) {
      if (segment.blockQuote) {
        return true;
      }
    }
    return false;
  }

  /**
   * F37：切片序列 → 块级 run 序列（连续 blockQuote 段为一个引用 run；
   * 嵌套引用（quote 含 quote，schema 允许完全包含）在 run 内按普通行内切片渲染，不再递归加条）。
   */
  private splitQuoteRuns(segments: Array<RichSegment>): Array<QuoteRun> {
    const runs: Array<QuoteRun> = [];
    let offset: number = 0;
    let current: QuoteRun | null = null;
    for (const segment of segments) {
      if (current === null || current.quote !== segment.blockQuote) {
        current = new QuoteRun();
        current.quote = segment.blockQuote;
        current.absStart = offset;
        runs.push(current);
      }
      current.segments.push(segment);
      current.plain += segment.text;
      offset += segment.text.length;
    }
    return runs;
  }

  /**
   * 切片文字色：链接色（incoming 用 ACCENT 蓝；outgoing 泡为 ACCENT 底，沿用既有的
   * 浅蓝次级色保证对比度）> 普通基色（白/主文字色）。
   */
  private segmentColorOf(segment: RichSegment): string {
    if (segment.link) {
      return this.model.isOutgoing ? ChatUi.LINK_OUT : ChatUi.LINK_IN;
    }
    return this.model.isOutgoing ? ChatUi.BUBBLE_TEXT_OUT : ChatUi.TEXT_PRIMARY;
  }

  /**
   * 切片装饰线：下划线/删除线合并计算（Span 的 decoration 为单一类型，二者同时命中时
   * 取 LineThrough——视觉主导，TDLib 中两者叠加也极罕见）。
   */
  private decorationOf(segment: RichSegment): DecorationStyleInterface {
    if (segment.strikethrough) {
      return { type: TextDecorationType.LineThrough, color: this.segmentColorOf(segment) };
    }
    if (segment.underline) {
      return { type: TextDecorationType.Underline, color: this.segmentColorOf(segment) };
    }
    return { type: TextDecorationType.None, color: Color.Black };
  }

  /** 链接切片点击：openLink 拉起系统浏览器/深链处理器（M5 简版，无内置预览） */
  private openExternalLink(url: string): void {
    const hostContext: Object | undefined = this.getUIContext().getHostContext();
    if (hostContext === undefined) {
      return;
    }
    const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
    // 打开失败（无可用处理器等）静默降级：错误对象可能携带 URL（属消息内容），不打日志
    context.openLink(url).catch((): void => {
    });
  }

  // ---------------- 点击动作 ----------------

  private handlePhotoClick(): void {
    if (this.selectionMode) {
      return; // 多选模式业务点击短路（M7-D3）
    }
    // FAILED 补救（M3-media 复审修复）：图片为自动预载，失败后无自愈路径——点击重拉一次
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.photoFileId;
    if (fileId !== 0 && store.isFailed(fileId) && !store.isActive(fileId)) {
      store.downloadFile(fileId, DownloadPriority.USER_ACTION, 0, 0);
      this.refreshPhotoState();
      return;
    }
    const hasSrc: boolean = (this.photoReady && this.photoUri.length > 0) || this.model.photoMini.length > 0;
    if (hasSrc) {
      this.onPhotoOpen(this.model.messageId);
    }
  }

  private handleVideoClick(): void {
    if (this.selectionMode) {
      return;
    }
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.videoFileId;
    if (fileId === 0) {
      return;
    }
    if (store.isReady(fileId)) {
      this.onVideoOpen(store.getLocalPath(fileId), this.model.videoFileName);
      return;
    }
    // 未就绪：触发/维持高优先下载，完成后观察者自动拉起播放
    if (!store.isActive(fileId) || store.isFailed(fileId)) {
      store.downloadFile(fileId, DownloadPriority.USER_ACTION, 0, 0);
    }
    this.videoRequested = true;
    this.videoDownloading = true;
    this.videoProgress = store.getProgress(fileId);
  }

  private handleDocumentClick(): void {
    if (this.selectionMode) {
      return;
    }
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.docFileId;
    if (fileId === 0) {
      return;
    }
    if (store.isReady(fileId)) {
      this.saveDocument();
      return;
    }
    if (!store.isActive(fileId) || store.isFailed(fileId)) {
      store.downloadFile(fileId, DownloadPriority.USER_ACTION, 0, 0);
    }
    this.docRequested = true;
    this.docState = DocActionState.DOWNLOADING;
    this.docProgress = store.getProgress(fileId);
  }

  /** 下载完成 → DocumentViewPicker 保存到用户目录 */
  private saveDocument(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const path: string = store.getLocalPath(this.model.docFileId);
    if (path.length === 0) {
      return;
    }
    const hostContext: Object | undefined = this.getUIContext().getHostContext();
    if (hostContext === undefined) {
      this.docState = DocActionState.FAILED;
      return;
    }
    const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
    this.docState = DocActionState.SAVING;
    MediaSaver.saveDocument(context, path, this.model.docFileName)
      .then((result: string): void => {
        if (result === SaveResult.SAVED) {
          this.docState = DocActionState.SAVED;
          this.docRequested = false;
        } else if (result === SaveResult.CANCELLED) {
          this.docState = DocActionState.READY;
          this.docRequested = false;
        } else {
          this.docState = DocActionState.FAILED;
        }
      })
      .catch((): void => {
        this.docState = DocActionState.FAILED;
      });
  }

  // ---------------- 下载态刷新 ----------------

  private refreshPhotoState(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.photoFileId;
    this.photoReady = fileId !== 0 && store.isReady(fileId);
    this.photoUri = this.photoReady ? store.getReadyUri(fileId) : '';
    this.photoProgress = fileId === 0 ? -1 : store.getProgress(fileId);
    this.photoFailed = fileId !== 0 && store.isFailed(fileId);
  }

  private refreshThumbState(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.videoThumbFileId;
    this.thumbReady = fileId !== 0 && store.isReady(fileId);
    this.thumbUri = this.thumbReady ? store.getReadyUri(fileId) : '';
  }

  private onVideoFileChanged(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.videoFileId;
    this.videoProgress = store.getProgress(fileId);
    this.videoDownloading = store.isActive(fileId);
    if (store.isReady(fileId) && this.videoRequested) {
      this.videoRequested = false;
      this.videoDownloading = false;
      this.onVideoOpen(store.getLocalPath(fileId), this.model.videoFileName);
    }
  }

  private onDocFileChanged(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.docFileId;
    this.docProgress = store.getProgress(fileId);
    if (store.isReady(fileId)) {
      if (this.docRequested) {
        this.saveDocument();
      } else {
        this.docState = DocActionState.READY;
      }
    } else if (store.isFailed(fileId)) {
      this.docState = DocActionState.FAILED;
    } else if (store.isActive(fileId)) {
      this.docState = DocActionState.DOWNLOADING;
    }
  }

  private refreshDocState(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const fileId: number = this.model.docFileId;
    if (fileId === 0) {
      return;
    }
    if (store.isReady(fileId)) {
      this.docState = DocActionState.READY;
    } else if (store.isActive(fileId)) {
      this.docState = DocActionState.DOWNLOADING;
    } else if (store.isFailed(fileId)) {
      this.docState = DocActionState.FAILED;
    } else {
      this.docState = DocActionState.IDLE;
    }
    this.docProgress = store.getProgress(fileId);
  }

  // ---------------- 展示辅助 ----------------

  /** 当前展示源：真图 > minithumbnail > 空（空走灰底占位） */
  private mediaSrc(): string {
    if (this.model.mediaKind === MediaKind.VIDEO) {
      if (this.thumbReady && this.thumbUri.length > 0) {
        return this.thumbUri;
      }
      return this.model.videoMini;
    }
    if (this.photoReady && this.photoUri.length > 0) {
      return this.photoUri;
    }
    return this.model.photoMini;
  }

  private mediaHeight(): number {
    let ratio: number = DEFAULT_ASPECT;
    if (this.model.mediaKind === MediaKind.VIDEO) {
      if (this.model.videoThumbWidth > 0 && this.model.videoThumbHeight > 0) {
        ratio = this.model.videoThumbWidth / this.model.videoThumbHeight;
      } else if (this.model.videoWidth > 0 && this.model.videoHeight > 0) {
        ratio = this.model.videoWidth / this.model.videoHeight; // 无 thumbnail：按本体原生比例（复审修复）
      }
    } else if (this.model.photoWidth > 0 && this.model.photoHeight > 0) {
      ratio = this.model.photoWidth / this.model.photoHeight;
    }
    if (!(ratio > 0.2 && ratio < 5)) {
      ratio = DEFAULT_ASPECT; // 极端长宽比（全景图/长截图）按默认，避免一行高柱
    }
    const height: number = MEDIA_WIDTH / ratio;
    return Math.min(height, MEDIA_MAX_HEIGHT);
  }

  /** 中心进度文案：图片在拉且未就绪显示百分比；视频仅在用户请求下载时显示 */
  private mediaProgressText(): string {
    if (this.model.mediaKind === MediaKind.VIDEO) {
      if (this.videoDownloading) {
        return this.videoProgress >= 0 ? `下载中 ${this.videoProgress}%` : '下载中…';
      }
      return '';
    }
    if (this.photoFailed && !this.photoReady) {
      return '下载失败 点击重试';
    }
    if (!this.photoReady && this.photoProgress >= 0) {
      return `${this.photoProgress}%`;
    }
    return '';
  }

  private docDisplayName(): string {
    return this.model.docFileName.length > 0 ? this.model.docFileName : '文件';
  }

  private docStatusText(): string {
    if (this.docState === DocActionState.DOWNLOADING) {
      return this.docProgress >= 0 ? `下载中 ${this.docProgress}%` : '下载中…';
    }
    if (this.docState === DocActionState.SAVING) {
      return '保存中…';
    }
    if (this.docState === DocActionState.SAVED) {
      return '已保存到用户目录';
    }
    if (this.docState === DocActionState.FAILED) {
      return '下载失败，点击重试';
    }
    if (this.docState === DocActionState.READY) {
      return this.model.docSizeText.length > 0 ? `${this.model.docSizeText} · 点击保存` : '点击保存';
    }
    return this.model.docSizeText.length > 0 ? `${this.model.docSizeText} · 点击下载` : '点击下载';
  }

  private docActionMark(): string {
    if (this.docState === DocActionState.DOWNLOADING) {
      return this.docProgress >= 0 ? `${this.docProgress}%` : '…';
    }
    if (this.docState === DocActionState.SAVING) {
      return '…';
    }
    if (this.docState === DocActionState.SAVED) {
      return '✓';
    }
    if (this.docState === DocActionState.FAILED) {
      return '!';
    }
    return '↓';
  }

  /** 状态角标：时钟 / 红色感叹号 / 单勾 / 双勾 */
  @Builder
  stateMark() {
    if (this.model.sendState === BubbleSendState.SENDING) {
      // 发送中：自绘小时钟（圆盘 + 指针），不依赖 emoji/符号资源
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 11, height: 11 })
          .fill(Color.Transparent)
          .stroke(this.model.isOutgoing ? ChatUi.SERVICE_TEXT_OUT : ChatUi.TEXT_SECONDARY)
          .strokeWidth(1)
        Rect({ width: 1, height: 3.5 })
          .fill(this.model.isOutgoing ? ChatUi.SERVICE_TEXT_OUT : ChatUi.TEXT_SECONDARY)
          .offset({ x: 0, y: -2.2 })
        Rect({ width: 3, height: 1 })
          .fill(this.model.isOutgoing ? ChatUi.SERVICE_TEXT_OUT : ChatUi.TEXT_SECONDARY)
          .offset({ x: 1.5, y: 0.5 })
      }
      .width(11)
      .height(11)
    } else if (this.model.sendState === BubbleSendState.FAILED) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: 13, height: 13 })
          .fill(ChatUi.BUBBLE_ERROR)
        Text('!')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
      }
      .width(13)
      .height(13)
    } else if (this.model.sendState === BubbleSendState.SENT) {
      Text(this.model.isRead ? '✓✓' : '✓')
        .fontSize(11)
        // 已读双勾弱化为浅色（Telegram 语义：单勾=已送出，双勾=已读）
        .fontColor(this.model.isRead ? ChatUi.DATE_TEXT_OUT : ChatUi.SERVICE_TEXT_OUT)
    }
  }
}

/** F30：空选区菜单——占位接管 Text 右键触发槽位，抑制系统默认文本右键菜单（防菜单闪现） */
@Builder
export function emptySelectionMenu() {
  Row()
    .width(0)
    .height(0)
}

/** F37：富文本块级 run（连续 blockQuote 段聚合；absStart = 在全消息文本中的绝对偏移） */
export class QuoteRun {
  quote: boolean = false;
  segments: Array<RichSegment> = new Array<RichSegment>();
  plain: string = '';
  absStart: number = 0;
}
