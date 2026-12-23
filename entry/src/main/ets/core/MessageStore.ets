/**
 * 消息数据仓库（M3）。单例。按 chatId 隔离。
 *
 * 数据流：
 *   TdClient 接收线程 → TdUpdateRouter（@type 路由）→ 本仓库 → onMessagesChanged(chatId) → ChatPanel
 *
 * 历史拉取（TDLib 1.8.63 契约，td_api.tl@f06b0bac 核对）：
 *   - getChatHistory(chat_id, from_message_id, offset:0, limit:50) 的结果对象 messages
 *     携带完整 message 数组（MessagesManager::get_dialog_history → get_messages_object 逐条
 *     get_message_object），响应经 @extra 等待取回——历史消息不走 updateNewMessage：
 *     add_message_to_dialog 对非 update 来源强制 need_update=false（MessagesManager.cpp
 *     `if (*need_update) { CHECK(from_update); }`），updateNewMessage 仅用于真正的新消息。
 *     入库路径双通道兼容（按 message id 去重），两条契约都不重不漏。
 *   - 上翻分页：from_message_id = 已加载最旧消息 id（响应含该条本身，去重后按「无新消息」判定到底）；
 *     404 Not Found 同样视为到底（与 loadChats 语义对齐，防御性兼容）。
 *
 * 发送（乐观 UI）：
 *   1. sendText 同步插入本地占位消息（id 取 -10^9 递减序列，避开 TDLib 本地临时 id 的小负数段），
 *      气泡立刻显示时钟态；
 *   2. sendMessage(chat_id, input_message_content:inputMessageText{text:formattedText{text}}) 带 @extra，
 *      响应为 TDLib 分配的临时 message（负数 id，sending_state=pending）：占位替换为临时消息；
 *   3. updateMessageSendSucceeded(message, old_message_id)：临时 id 替换为真实 message（正数 id，已发送）；
 *   4. updateMessageSendFailed(message, old_message_id, error)：入库 TDLib 返回的失败 message
 *      （sending_state=messageSendingStateFailed，气泡红色感叹号，点击重试 = deleteMessages + 重发）。
 *   注：发送的临时消息也会走 updateNewMessage（1.8.0 起 updateNewMessage 覆盖所有已发送消息），
 *   与 sendMessage 响应可能构成双气泡窗口——按 chatId+文本 消费未决占位并按 id 去重兜平。
 *
 * 缓存策略：内存缓存只保留最近激活的 2 个会话（简单 LRU：激活即提到队首，超限淘汰队尾）。
 *   消息正文全部驻内存代价高（千级历史 × 常驻会话），TDLib 侧数据库自有全量；被淘汰会话重激活时
 *   自动重新拉首屏。当前 TDLib 打开的会话（openChat）只保留 1 个：切换会话先 closeChat 旧会话
 *   （supergroup/channel 的更新仅对已打开会话下发，关闭即停更），重激活时刷新首屏自愈陈旧数据。
 *
 * 日志红线：消息内容/标题一律不打日志（真机即真实聊天内容），仅记录 chatId/messageId/数量。
 */
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TdClient } from '../tdlib/TdClient';
import { TdUpdateRouter, TdRouteHandler } from './TdUpdateRouter';
import { ChatListStore } from './ChatListStore';
import { TdReq, TdUpdate, TdField, TdMessageContent, TdInputMessage, TdMessageSource, TdSendingState, TdSchedulingState, TdType, ErrorType } from './TdConstants';
import { CallbackAnswer } from './InlineKeyboardModel';
import { TdJson } from './TdJson';

const TAG: string = 'MessageStore';
const LOG_DOMAIN: number = 0x0012;
/** 历史分页大小（TDLib 上限 100，自述最优值为屏幕可见数 10 倍，M3 取 50） */
const PAGE_SIZE: number = 50;
const HISTORY_TIMEOUT_MS: number = 15000;
const SEND_TIMEOUT_MS: number = 15000;
/** TDLib 表示「已到底」的错误（HTTP 语义 404 透传） */
const ALL_LOADED_ERROR: string = 'not found';
/** 内存缓存保留的会话数（简单 LRU 上限） */
const CACHED_CHAT_LIMIT: number = 2;
/** 本地占位 id 基准：负数且远离 TDLib 本地临时 id 段（小负数），避免同 chat 内撞 id */
const LOCAL_ID_BASE: number = -1000000000;
/** 打开会话时上报已读的消息条数上限 */
const VIEW_COUNT_LIMIT: number = 20;
/** 跳转定位的上下文窗口参数（M6-2/5）：offset=-15 且 limit=40 ≥ |offset|（schema 约束） */
const JUMP_CONTEXT_BEFORE: number = 15;
const JUMP_CONTEXT_LIMIT: number = 40;
/** 会话内搜索结果上限（M6-5） */
const SEARCH_RESULT_LIMIT: number = 50;

export type MessageStoreObserver = (chatId: number) => void;

/** 单会话消息缓存（消息数组按时间升序：正数 server id 升序在前，本地/临时负数 id 按发送顺序居尾） */
interface ChatMessageCache {
  chatId: number;
  /** 论坛话题 id（0 = 非话题视图；同会话切换话题时缓存重置） */
  threadId: number;
  messages: Array<Record<string, Object>>;
  /** 是否还有更旧消息可上翻 */
  hasMore: boolean;
  /** 已加载最旧的正数 message id（上翻分页游标；0 = 尚无） */
  oldestLoadedId: number;
  /** 首屏是否已请求过（含重激活后的刷新请求） */
  initialRequested: boolean;
  /** 上翻请求在途标记（首屏刷新不占坑：合并入库幂等） */
  loadingOlder: boolean;
  /** 已读回执游标：自己发出去向消息中已读的最大 id（updateChatReadOutbox 维护） */
  lastReadOutboxId: number;
  /** 已上报 viewMessages 的最大正数 id（避免重复上报） */
  lastViewedMaxId: number;
  /** 会话关闭期停更标记（supergroup/channel）：重激活时缓存不可信，丢弃重拉（M2 复审修复） */
  stale: boolean;
  /**
   * 缓存世代（M5 复审 LOW 修复）：stale 重置时自增。在途 getChatHistory 响应落定时
   * 比对世代，不一致即丢弃——防止上翻响应把陈旧消息并回刚被丢弃重拉的缓存。
   * 取值来自仓库级单调序列（cacheGenerationSeq），缓存淘汰重建后两代永不重号。
   */
  generation: number;
}

/** 发送在途登记：@extra → 本地占位（响应到达后占位 → TDLib 临时消息） */
interface PendingSend {
  chatId: number;
  localId: number;
  text: string;
}

export class MessageStore {
  private static instance: MessageStore | null = null;

  private caches: Map<number, ChatMessageCache> = new Map();
  /**
   * F23：消息属性缓存 `chatId:messageId → can_be_edited`。
   * 编辑可用性以 TDLib `getMessageProperties` 为准（免费/付费账号编辑窗口不同，客户端 48h 估算不准）；
   * 查询是异步 IPC，气泡先用旧的 48h 估算兜底，属性回来后再刷新一次投影。
   */
  private canEditCache: Map<string, boolean> = new Map();
  private canEditInflight: Set<string> = new Set();
  /** LRU 顺序（队首最新激活）；超限淘汰队尾 */
  private recentChatIds: Array<number> = [];
  private observers: Array<MessageStoreObserver> = [];
  private started: boolean = false;
  /** F14：scheduled 消息缓存（chatId → 服务端序列表；与正常历史 cache 严格隔离） */
  private scheduledCache: Map<number, Array<Record<string, Object>>> = new Map();
  /** F14：会话是否存在 scheduled 消息（updateChatHasScheduledMessages 驱动） */
  private hasScheduledFlag: Map<number, boolean> = new Map();
  private activeChatId: number = 0;
  /** 当前激活的话题 id（0 = 普通会话视图；sendText/requestHistory 依此路由） */
  private activeThreadId: number = 0;
  private actionSeq: number = 0;
  /** 置顶消息查询序号（queryPinnedMessage） */
  private pinnedQuerySeq: number = 0;
  private localIdSeq: number = 0;
  /** 缓存世代单调序列（createCache / stale 重置取号；见 ChatMessageCache.generation） */
  private cacheGenerationSeq: number = 0;
  private pendingSends: Map<string, PendingSend> = new Map();

  private constructor() {
  }

  static getInstance(): MessageStore {
    if (MessageStore.instance === null) {
      MessageStore.instance = new MessageStore();
    }
    return MessageStore.instance;
  }

  // ---------------- 生命周期与路由 ----------------

  // 路由 handler 提为成员：重登录（reset→start）后重复 register 由 Router 去重，防双重分发
  private readonly onNewMessage: TdRouteHandler = (update: Record<string, Object>): void => {
    this.handleNewMessage(TdJson.readRecord(update, TdField.MESSAGE));
  };

  private readonly onSendSucceeded: TdRouteHandler = (update: Record<string, Object>): void => {
    this.handleSendSettled(update, true);
  };

  private readonly onSendFailed: TdRouteHandler = (update: Record<string, Object>): void => {
    this.handleSendSettled(update, false);
  };

  private readonly onMessageContent: TdRouteHandler = (update: Record<string, Object>): void => {
    const chatId: number = this.readChatId(update);
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    const messageId: number = TdJson.readNumber(update, TdField.MESSAGE_ID);
    const message: Record<string, Object> | undefined = this.findById(cache, messageId);
    if (message === undefined) {
      return;
    }
    const newContent: Record<string, Object> | null = TdJson.readRecord(update, TdField.NEW_CONTENT);
    if (newContent !== null) {
      message[TdField.CONTENT] = newContent;
      this.notifyChanged(chatId);
    }
  };

  private readonly onDeleteMessages: TdRouteHandler = (update: Record<string, Object>): void => {
    // from_cache=true：TDLib 关会话后把消息移出自身缓存（非真删除），保留本仓库缓存避免自毁；
    // 仅处理真删除（from_cache=false，含对方撤回/服务端删除）
    const fromCache: Object | undefined = update[TdField.FROM_CACHE];
    if (fromCache === true) {
      return;
    }
    const chatId: number = this.readChatId(update);
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    const idsObj: Object | undefined = update[TdField.MESSAGE_IDS];
    if (!Array.isArray(idsObj)) {
      return;
    }
    const ids: Array<Object> = idsObj as Array<Object>;
    let removed: number = 0;
    // F14：真删除同步清理 scheduledCache（deleteScheduled 的列表刷新依赖
    // getChatScheduledMessages 响应，本机 TDLib 下该响应不可达——见 F14 文档 §5）
    const schedList: Array<Record<string, Object>> | undefined = this.scheduledCache.get(chatId);
    if (schedList !== undefined) {
      const left: Array<Record<string, Object>> = schedList.filter((m: Record<string, Object>): boolean =>
        !ids.some((i: Object): boolean => typeof i === 'number' &&
          TdJson.readNumber(m, TdField.ID) === i as number));
      if (left.length !== schedList.length) {
        if (left.length === 0) {
          this.scheduledCache.delete(chatId);
        } else {
          this.scheduledCache.set(chatId, left);
        }
        this.hasScheduledFlag.set(chatId, left.length > 0);
        this.notifyChanged(chatId);
      }
    }
    for (const item of ids) {
      if (typeof item !== 'number') {
        continue;
      }
      if (this.removeById(cache, item)) {
        removed += 1;
      }
    }
    if (removed > 0) {
      hilog.info(LOG_DOMAIN, TAG, 'deleteMessages: chat=%{public}s removed=%{public}d', `${chatId}`, removed);
      this.notifyChanged(chatId);
    }
  };

  // F14：scheduled 消息首条/清空 → 入口条可见性翻转；面板打开态由调用方重拉列表
  private readonly onHasScheduled: TdRouteHandler = (update: Record<string, Object>): void => {
    const chatId: number = this.readChatId(update);
    if (chatId === 0) {
      return;
    }
    const flag: boolean = update[TdField.HAS_SCHEDULED_MESSAGES] === true;
    this.hasScheduledFlag.set(chatId, flag);
    if (!flag) {
      this.scheduledCache.delete(chatId);
    }
    this.notifyChanged(chatId);
  };

  private readonly onChatReadOutbox: TdRouteHandler = (update: Record<string, Object>): void => {
    const chatId: number = this.readChatId(update);
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    const lastRead: number = TdJson.readNumber(update, TdField.LAST_READ_OUTBOX_MESSAGE_ID);
    if (lastRead > cache.lastReadOutboxId) {
      cache.lastReadOutboxId = lastRead;
      this.notifyChanged(chatId);
    }
  };

  /**
   * 发送贴纸（M7-A2）：本地占位（emoji 气泡）→ sendMessage + inputMessageSticker
   * {sticker:inputFileId{id}}——已存在的贴纸文件按 file_id 重发（inputFileId schema 核对存在；
   * 服务端拒绝时降级路径：先 download 再 inputFileLocal，登记计划 §7）。
   * width/height 缺省 512（官方贴纸标准尺寸）。
   */
  sendSticker(chatId: number, sticker: Record<string, Object>): void {
    if (chatId === 0 || !this.started) {
      return;
    }
    const emoji: string = TdJson.readString(sticker, TdField.EMOJI);
    const width: number = TdJson.readNumberOr(sticker, TdField.WIDTH, 512);
    const height: number = TdJson.readNumberOr(sticker, TdField.HEIGHT, 512);
    const stickerFile: Record<string, Object> | null = TdJson.asRecord(sticker[TdField.STICKER]);
    const fileId: number = stickerFile === null ? 0 : TdJson.readNumberOr(stickerFile, TdField.ID, 0);
    if (fileId === 0) {
      return;
    }
    this.localIdSeq += 1;
    const localId: number = LOCAL_ID_BASE - this.localIdSeq;
    const placeholderContent: Record<string, Object> = {
      ['@type']: TdMessageContent.STICKER,
      'sticker': {
        ['@type']: 'sticker',
        'emoji': emoji,
        'width': width,
        'height': height
      } as Record<string, Object>
    };
    const sendingState: Record<string, Object> = { ['@type']: TdSendingState.PENDING };
    const placeholder: Record<string, Object> = {
      'id': localId,
      'chat_id': chatId,
      'is_outgoing': true,
      'date': Math.floor(Date.now() / 1000),
      'content': placeholderContent,
      'sending_state': sendingState
    };
    const cache: ChatMessageCache = this.ensureCache(chatId);
    this.insertMessage(cache, placeholder);

    this.actionSeq += 1;
    const extra: string = `sendSticker_${this.actionSeq}`;
    const pending: PendingSend = { chatId: chatId, localId: localId, text: `[贴纸 ${emoji}]` };
    this.pendingSends.set(extra, pending);
    TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        this.pendingSends.delete(extra);
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          this.markPlaceholderFailed(chatId, localId, '发送失败');
          this.notifyChanged(chatId);
          return;
        }
        const live: ChatMessageCache | undefined = this.caches.get(chatId);
        if (live === undefined) {
          return;
        }
        this.removeById(live, localId);
        const tempMessage: Record<string, Object> | null = TdJson.asRecord(update);
        if (tempMessage !== null) {
          this.insertMessage(live, tempMessage);
        }
        this.notifyChanged(chatId);
      })
      .catch((reason: string): void => {
        this.pendingSends.delete(extra);
        this.markPlaceholderFailed(chatId, localId, '发送超时');
        this.notifyChanged(chatId);
      });
    const stickerInput: Record<string, Object> = { ['@type']: 'inputFileId', 'id': fileId };
    const inputContent: Record<string, Object> = {
      ['@type']: 'inputMessageSticker',
      'sticker': stickerInput,
      'width': width,
      'height': height,
      'emoji': emoji
    };
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': inputContent
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'sendSticker: chat=%{public}s fileId=%{public}d', `${chatId}`, fileId);
  }

  /**
   * 发送 GIF/动画（M7-A3）：1.8.63 无 savedGifs（GIF 已并入 webm 动画贴纸），
   * 入参为 recent stickers 中的 webm 项 → inputMessageAnimation{animation:inputFileId{id}}。
   * duration 传 0（TDLib 自文件探测）；乐观占位 '[GIF]'（updateMessageContent 到达刷新）。
   */
  sendAnimation(chatId: number, sticker: Record<string, Object>): void {
    if (chatId === 0 || !this.started) {
      return;
    }
    const width: number = TdJson.readNumberOr(sticker, TdField.WIDTH, 512);
    const height: number = TdJson.readNumberOr(sticker, TdField.HEIGHT, 512);
    const stickerFile: Record<string, Object> | null = TdJson.asRecord(sticker[TdField.STICKER]);
    const fileId: number = stickerFile === null ? 0 : TdJson.readNumberOr(stickerFile, TdField.ID, 0);
    if (fileId === 0) {
      return;
    }
    this.localIdSeq += 1;
    const localId: number = LOCAL_ID_BASE - this.localIdSeq;
    const placeholderContent: Record<string, Object> = {
      ['@type']: TdMessageContent.ANIMATION,
      'animation': { ['@type']: 'animation', 'width': width, 'height': height } as Record<string, Object>
    };
    const sendingState: Record<string, Object> = { ['@type']: TdSendingState.PENDING };
    const placeholder: Record<string, Object> = {
      'id': localId,
      'chat_id': chatId,
      'is_outgoing': true,
      'date': Math.floor(Date.now() / 1000),
      'content': placeholderContent,
      'sending_state': sendingState
    };
    const cache: ChatMessageCache = this.ensureCache(chatId);
    this.insertMessage(cache, placeholder);

    this.actionSeq += 1;
    const extra: string = `sendAnimation_${this.actionSeq}`;
    const pending: PendingSend = { chatId: chatId, localId: localId, text: '[GIF]' };
    this.pendingSends.set(extra, pending);
    TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        this.pendingSends.delete(extra);
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          this.markPlaceholderFailed(chatId, localId, '发送失败');
          this.notifyChanged(chatId);
          return;
        }
        const live: ChatMessageCache | undefined = this.caches.get(chatId);
        if (live === undefined) {
          return;
        }
        this.removeById(live, localId);
        const tempMessage: Record<string, Object> | null = TdJson.asRecord(update);
        if (tempMessage !== null) {
          this.insertMessage(live, tempMessage);
        }
        this.notifyChanged(chatId);
      })
      .catch((reason: string): void => {
        this.pendingSends.delete(extra);
        this.markPlaceholderFailed(chatId, localId, '发送超时');
        this.notifyChanged(chatId);
      });
    const animationInput: Record<string, Object> = { ['@type']: 'inputFileId', 'id': fileId };
    const inputContent: Record<string, Object> = {
      ['@type']: 'inputMessageAnimation',
      'animation': animationInput,
      'duration': 0,
      'width': width,
      'height': height
    };
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': inputContent
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'sendAnimation: chat=%{public}s fileId=%{public}d', `${chatId}`, fileId);
  }

  /**
   * 设置/切换 reaction（M7-D1）：emoji 非空=add（官方自动切换同消息已有反应），
   * 空串=remove（移除自己的）。结果经 updateMessageReactions 驱动刷新。
   */
  setReaction(chatId: number, messageId: number, emoji: string): void {
    if (chatId === 0 || messageId <= 0 || !this.started) {
      return;
    }
    if (emoji.length === 0) {
      // 移除需提供 reaction_type——由调用方传当前 chosen emoji（见 ChatPanel.onReactionTap）
      return;
    }
    const reactionType: Record<string, Object> = { ['@type']: TdType.REACTION_TYPE_EMOJI, 'emoji': emoji };
    const request: Record<string, Object> = {
      ['@type']: TdReq.ADD_MESSAGE_REACTION,
      'chat_id': chatId,
      'message_id': messageId,
      'reaction_type': reactionType,
      'is_big': false,
      'update_recent_reactions': true
    };
    TdClient.getInstance().send(request);
  }

  /** 移除自己的 reaction（M7-D1） */
  removeReaction(chatId: number, messageId: number, emoji: string): void {
    if (chatId === 0 || messageId <= 0 || emoji.length === 0 || !this.started) {
      return;
    }
    const reactionType: Record<string, Object> = { ['@type']: TdType.REACTION_TYPE_EMOJI, 'emoji': emoji };
    const request: Record<string, Object> = {
      ['@type']: TdReq.REMOVE_MESSAGE_REACTION,
      'chat_id': chatId,
      'message_id': messageId,
      'reaction_type': reactionType
    };
    TdClient.getInstance().send(request);
  }

  /** 置顶/取消置顶消息（M7-D2）：结果经消息/会话更新流驱动（is_pinned 随消息对象下发） */
  setPinned(chatId: number, messageId: number, pinned: boolean): void {
    if (chatId === 0 || messageId <= 0 || !this.started) {
      return;
    }
    const request: Record<string, Object> = pinned
      ? {
        ['@type']: TdReq.PIN_CHAT_MESSAGE,
        'chat_id': chatId,
        'message_id': messageId,
        'disable_notification': false,
        'only_for_self': false
      }
      : {
        ['@type']: TdReq.UNPIN_CHAT_MESSAGE,
        'chat_id': chatId,
        'message_id': messageId
      };
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'setPinned: chat=%{public}s id=%{public}d pin=%{public}s',
      `${chatId}`, `${messageId}`, `${pinned}`);
  }

  /**
   * 发送语音消息（M7-F2）：本地占位（时长气泡）→ sendMessage +
   * inputMessageVoiceNote{voice_note:inputFileLocal{录制文件}, duration}——
   * waveform 服务端生成下发（入参 schema 允许缺省，客户端不传）。
   */
  sendVoiceNote(chatId: number, filePath: string, durationSec: number, waveform: string = ''): void {
    if (chatId === 0 || filePath.length === 0 || durationSec <= 0 || !this.started) {
      return;
    }
    this.localIdSeq += 1;
    const localId: number = LOCAL_ID_BASE - this.localIdSeq;
    const placeholderVoice: Record<string, Object> = {
      ['@type']: 'voiceNote',
      'duration': durationSec
    };
    if (waveform.length > 0) {
      placeholderVoice[TdField.WAVEFORM] = waveform;
    }
    const placeholderContent: Record<string, Object> = {
      ['@type']: TdMessageContent.VOICE_NOTE,
      'voice_note': placeholderVoice
    };
    const sendingState: Record<string, Object> = { ['@type']: TdSendingState.PENDING };
    const placeholder: Record<string, Object> = {
      'id': localId,
      'chat_id': chatId,
      'is_outgoing': true,
      'date': Math.floor(Date.now() / 1000),
      'content': placeholderContent,
      'sending_state': sendingState
    };
    const cache: ChatMessageCache = this.ensureCache(chatId);
    this.insertMessage(cache, placeholder);
    hilog.info(LOG_DOMAIN, TAG, 'sendVoiceNote: chat=%{public}s dur=%{public}d wf=%{public}d',
      `${chatId}`, durationSec, waveform.length);

    this.actionSeq += 1;
    const extra: string = `sendVoice_${this.actionSeq}`;
    const pending: PendingSend = { chatId: chatId, localId: localId, text: `[语音]` };
    this.pendingSends.set(extra, pending);
    TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        this.pendingSends.delete(extra);
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          this.markPlaceholderFailed(chatId, localId, '发送失败');
          this.notifyChanged(chatId);
          return;
        }
        const live: ChatMessageCache | undefined = this.caches.get(chatId);
        if (live === undefined) {
          return;
        }
        this.removeById(live, localId);
        const tempMessage: Record<string, Object> | null = TdJson.asRecord(update);
        if (tempMessage !== null) {
          this.insertMessage(live, tempMessage);
        }
        this.notifyChanged(chatId);
      })
      .catch((reason: string): void => {
        this.pendingSends.delete(extra);
        this.markPlaceholderFailed(chatId, localId, '发送超时');
        this.notifyChanged(chatId);
      });
    const voiceFile: Record<string, Object> = { ['@type']: 'inputFileLocal', 'path': filePath };
    const inputContent: Record<string, Object> = {
      ['@type']: 'inputMessageVoiceNote',
      'voice_note': voiceFile,
      'duration': durationSec
    };
    if (waveform.length > 0) {
      inputContent[TdField.WAVEFORM] = waveform;
    }
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': inputContent
    };
    request[TdField.EXTRA] = extra;
    this.pendingVoiceCleanup.set(filePath, chatId.toString()); // 上传完成后清理（PR36 审计 P1）
    TdClient.getInstance().send(request);
  }

  /** 语音已听上报（M6-6）：openMessageContent——is_listened 由 updateMessageContent 刷新 */
  reportListened(chatId: number, messageId: number): void {
    if (chatId === 0 || messageId <= 0 || !this.started) {
      return;
    }
    TdClient.getInstance().send({
      ['@type']: TdReq.OPEN_MESSAGE_CONTENT,
      'chat_id': chatId,
      'message_id': messageId
    });
  }

  // 消息被编辑（M6-3）：edit_date 写回缓存消息——updateMessageContent 只带内容不带 edit_date，
  // 「已编辑」标记依赖本更新即时出现（PR15 审计 P1-1）
  private readonly onMessageEdited: TdRouteHandler = (update: Record<string, Object>): void => {    const chatId: number = this.readChatId(update);
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    const messageId: number = TdJson.readNumber(update, TdField.MESSAGE_ID);
    const message: Record<string, Object> | undefined = this.findById(cache, messageId);
    if (message === undefined) {
      return;
    }
    message[TdField.EDIT_DATE] = TdJson.readNumber(update, TdField.EDIT_DATE);
    this.notifyChanged(chatId);
  };

  // 语音录制临时文件清理（PR36 审计 P1：事件驱动——updateFile
  // remote.is_uploading_completed=true 且路径匹配 pending 表时删除；原 60s 定时器
  // 在弱网长上传下会竞态删除导致发送失败）
  private pendingVoiceCleanup: Map<string, string> = new Map(); // path -> chatId 标记（值无语义，键查重）

  private readonly onVoiceFileUploaded: TdRouteHandler = (update: Record<string, Object>): void => {
    if (this.pendingVoiceCleanup.size === 0) {
      return;
    }
    const file: Record<string, Object> | null = TdJson.asRecord(update[TdField.FILE]);
    if (file === null) {
      return;
    }
    const local: Record<string, Object> | null = TdJson.asRecord(file[TdField.LOCAL]);
    if (local === null) {
      return;
    }
    const path: Object | undefined = local[TdField.PATH];
    const localPath: string = typeof path === 'string' ? path : '';
    if (localPath.length === 0 || !this.pendingVoiceCleanup.has(localPath)) {
      return;
    }
    const remote: Record<string, Object> | null = TdJson.asRecord(file['remote']);
    if (remote === null || remote['is_uploading_completed'] !== true) {
      return;
    }
    this.pendingVoiceCleanup.delete(localPath);
    setTimeout((): void => {
      try {
        fileIo.unlinkSync(localPath);
      } catch (err) {
        // 已清理：忽略
      }
    }, 3000);
    hilog.info(LOG_DOMAIN, TAG, 'voice temp cleaned after upload');
  };

  // 交互信息变更（M7-D1；PR30 审计 P0-A：updateMessageReactions 为 bot 专用，
  // 用户端 reactions/计数变更整对象经 updateMessageInteractionInfo 下发）
  private readonly onMessageInteractionInfo: TdRouteHandler = (update: Record<string, Object>): void => {
    const chatId: number = this.readChatId(update);
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    const messageId: number = TdJson.readNumber(update, TdField.MESSAGE_ID);
    const message: Record<string, Object> | undefined = this.findById(cache, messageId);
    if (message === undefined) {
      return;
    }
    const info: Record<string, Object> | null = TdJson.asRecord(update[TdField.INTERACTION_INFO]);
    if (info === null) {
      return;
    }
    message[TdField.INTERACTION_INFO] = info;
    this.notifyChanged(chatId);
  };

  /** 登录就绪后触发（幂等）：挂路由。由 Index 会话仓库生命周期同步调用 */
  start(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    const router: TdUpdateRouter = TdUpdateRouter.getInstance();
    router.register(TdUpdate.NEW_MESSAGE, this.onNewMessage);
    router.register(TdUpdate.MESSAGE_SEND_SUCCEEDED, this.onSendSucceeded);
    router.register(TdUpdate.MESSAGE_SEND_FAILED, this.onSendFailed);
    router.register(TdUpdate.MESSAGE_CONTENT, this.onMessageContent);
    router.register(TdUpdate.DELETE_MESSAGES, this.onDeleteMessages);
    router.register(TdUpdate.CHAT_READ_OUTBOX, this.onChatReadOutbox);
    router.register(TdUpdate.CHAT_HAS_SCHEDULED_MESSAGES, this.onHasScheduled);
    router.register(TdUpdate.MESSAGE_EDITED, this.onMessageEdited);
    router.register(TdUpdate.MESSAGE_INTERACTION_INFO, this.onMessageInteractionInfo);
    router.register(TdUpdate.UPDATE_FILE, this.onVoiceFileUploaded);
    hilog.info(LOG_DOMAIN, TAG, 'started');
  }

  /** 登出/会话结束（authState 离开 ready）后重置；通知观察者清空 UI（防登录页返回键回看旧消息） */
  reset(): void {
    if (!this.started && this.caches.size === 0) {
      return;
    }
    const affected: Array<number> = this.recentChatIds.slice();
    if (this.activeChatId !== 0 && !affected.includes(this.activeChatId)) {
      affected.push(this.activeChatId);
    }
    this.caches.clear();
    this.recentChatIds = [];
    this.pendingSends.clear();
    this.pendingVoiceCleanup.clear();
    this.scheduledCache.clear();
    this.hasScheduledFlag.clear();
    this.activeChatId = 0;
    this.started = false;
    for (const chatId of affected) {
      this.notifyChanged(chatId);
    }
    hilog.info(LOG_DOMAIN, TAG, 'reset for next login');
  }

  // ---------------- 会话激活（ChatPanel 生命周期入口） ----------------

  /** 打开会话：LRU 提队 + openChat + 首屏拉取（已缓存则刷新合并，自愈 closeChat 期间的停更） */
  activateChat(chatId: number, threadId: number = 0): void {
    if (chatId === 0 || !this.started) {
      return;
    }
    this.activeChatId = chatId;
    this.activeThreadId = threadId;
    this.touchLru(chatId);
    let cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      cache = this.createCache(chatId);
    }
    if (cache.stale) {
      // supergroup/channel 关闭期停更：缓存不可信（有缺口+删除残留），丢弃重拉
      // （M2 复审 MEDIUM 修复：只增合并无法自愈 >1 页缺口与删除残留）
      // M5 复审 LOW 修复：世代自增使在途上翻响应整体作废（见 requestHistory 比对）
      this.cacheGenerationSeq += 1;
      cache.generation = this.cacheGenerationSeq;
      cache.messages = [];
      cache.oldestLoadedId = 0;
      cache.hasMore = true;
      cache.loadingOlder = false;
      cache.stale = false;
    }
    if (cache.threadId !== threadId) {
      // 同会话切换话题：消息集不同，整体重拉（世代自增作废在途响应，沿 stale 重置套路）
      this.cacheGenerationSeq += 1;
      cache.generation = this.cacheGenerationSeq;
      cache.messages = [];
      cache.oldestLoadedId = 0;
      cache.hasMore = true;
      cache.loadingOlder = false;
      cache.threadId = threadId;
    }
    // openChat：supergroup/channel 的消息更新仅对已打开会话下发（td_api.tl openChat 注释）
    // 注：对象字面量键须为字符串字面量（ArkTS arkts-identifiers-as-prop-names，沿 M2 风格），
    // 读取侧仍统一走 TdField 常量
    TdClient.getInstance().send({ ['@type']: TdReq.OPEN_CHAT, 'chat_id': chatId });
    if (!cache.initialRequested) {
      cache.initialRequested = true;
      this.requestHistory(chatId, 0);
    } else {
      // 重激活：关闭期间可能停更，刷新首屏（合并入库幂等，不重置上翻游标）
      this.requestHistory(chatId, 0);
    }
  }

  /** 关闭会话（ChatPanel aboutToDisappear）：closeChat 停止该会话的后续更新下发；缓存保留待 LRU 淘汰 */
  deactivateChat(chatId: number): void {
    if (chatId === 0 || this.activeChatId !== chatId) {
      return;
    }
    this.activeChatId = 0;
    // supergroup/channel 关闭后更新停发，缓存将不再自愈——标 stale，重激活时丢弃重拉
    const chat: Record<string, Object> | undefined =
      ChatListStore.getInstance().getChat(chatId);
    if (chat !== undefined) {
      const typeObj: Object | undefined = chat['type'];
      if (typeof typeObj === 'object' && typeObj !== null) {
        const type = typeObj as Record<string, Object>;
        const tObj: Object | undefined = type['@type'];
        const t: string = typeof tObj === 'string' ? tObj as string : '';
        if (t === 'chatTypeSupergroup') {
          const cache: ChatMessageCache | undefined = this.caches.get(chatId);
          if (cache !== undefined) {
            cache.stale = true;
          }
        }
      }
    }
    TdClient.getInstance().send({ ['@type']: TdReq.CLOSE_CHAT, 'chat_id': chatId });
  }

  // ---------------- UI 访问器 ----------------

  getMessages(chatId: number): Array<Record<string, Object>> {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    return cache === undefined ? new Array<Record<string, Object>>() : cache.messages;
  }

  /** 首屏是否已就位（UI 区分「加载中」与「暂无消息」空态用） */
  hasCache(chatId: number): boolean {
    return this.caches.has(chatId);
  }

  /**
   * 首屏仍在拉取中（M5 空态语义修正）：缓存已建、已请求过、尚无任何消息且未判定到底。
   * 覆盖两态：首屏请求在途 / stale 重置后的重拉在途——均应显示「加载中…」而非「暂无消息」。
   */
  isFirstPagePending(chatId: number): boolean {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    return cache !== undefined && cache.initialRequested && cache.messages.length === 0 &&
      cache.hasMore && !cache.loadingOlder;
  }

  canLoadOlder(chatId: number): boolean {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    // oldestLoadedId>0：首屏未到（含首请求在途）不翻页，避免重复拉首页
    return cache !== undefined && cache.initialRequested && cache.oldestLoadedId > 0 &&
      cache.hasMore && !cache.loadingOlder;
  }

  isLoadingOlder(chatId: number): boolean {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    return cache !== undefined && cache.loadingOlder;
  }

  /** 自己发送的消息是否已被对方读取（updateChatReadOutbox 游标判定） */
  isOutgoingRead(chatId: number, messageId: number): boolean {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    return cache !== undefined && messageId > 0 && messageId <= cache.lastReadOutboxId;
  }

  addObserver(observer: MessageStoreObserver): void {
    if (!this.observers.includes(observer)) {
      this.observers.push(observer);
    }
  }

  removeObserver(observer: MessageStoreObserver): void {
    const index: number = this.observers.indexOf(observer);
    if (index >= 0) {
      this.observers.splice(index, 1);
    }
  }

  /**
   * 上报已读：取缓存内最新的 ≤20 条正数 id 发 viewMessages（source=messageSourceChatHistory）。
   * 已读判定：TDLib need_read = force_read || is_dialog_history（MessagesManager 实现），
   * 即 dialog history 来源本身即触发已读，与 openChat 无关；force_read 的语义是
   * 「会话关闭时也强制置已读」。无新增（≤上次上报游标）时跳过。
   */
  markViewedUpToLatest(chatId: number): void {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined || this.activeChatId !== chatId) {
      return;
    }
    const ids: Array<number> = [];
    for (let i: number = cache.messages.length - 1; i >= 0 && ids.length < VIEW_COUNT_LIMIT; i--) {
      const id: number = TdJson.readNumber(cache.messages[i], TdField.ID);
      if (id > 0) {
        ids.push(id);
      }
    }
    if (ids.length === 0) {
      return;
    }
    const maxId: number = ids[0];
    if (maxId <= cache.lastViewedMaxId) {
      return;
    }
    cache.lastViewedMaxId = maxId;
    const source: Record<string, Object> = { ['@type']: TdMessageSource.CHAT_HISTORY };
    const request: Record<string, Object> = {
      ['@type']: TdReq.VIEW_MESSAGES,
      'chat_id': chatId,
      'message_ids': ids,
      'source': source,
      'force_read': false
    };
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'viewMessages: chat=%{public}s count=%{public}d', `${chatId}`, ids.length);
  }

  // ---------------- 历史分页 ----------------

  /** 上翻加载更旧消息：滚动到顶触发；到底判定 = 空结果 / 无新消息 / 404 */
  loadOlder(chatId: number): void {
    if (!this.canLoadOlder(chatId)) {
      return;
    }
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    cache.loadingOlder = true;
    this.requestHistory(chatId, cache.oldestLoadedId);
    this.notifyChanged(chatId);
  }

  private requestHistory(chatId: number, fromMessageId: number): void {
    this.actionSeq += 1;
    const extra: string = `getChatHistory_${this.actionSeq}`;
    const isOlderPage: boolean = fromMessageId > 0;
    const snapshotCache: ChatMessageCache | undefined = this.caches.get(chatId);
    const snapshotLength: number = snapshotCache === undefined ? 0 : snapshotCache.messages.length;
    // 捕获缓存世代（M5 复审 LOW 修复）：响应落定时世代不一致（stale 重置已发生）即整体丢弃
    const generation: number = snapshotCache === undefined ? 0 : snapshotCache.generation;
    TdUpdateRouter.getInstance().waitForExtra(extra, HISTORY_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        const cache: ChatMessageCache | undefined = this.caches.get(chatId);
        if (cache === undefined) {
          return; // 请求在途时会话被 LRU 淘汰：丢弃（重激活会重新拉取）
        }
        if (cache.generation !== generation) {
          // stale 重置后的迟到响应：内容不可信（缺口/删除残留），整体丢弃，不碰 loadingOlder
          // （重置时已复位，此处再写反而会覆盖重拉请求的在途标记）
          hilog.info(LOG_DOMAIN, TAG, 'history dropped by generation: chat=%{public}s from=%{public}d',
            `${chatId}`, fromMessageId);
          return;
        }
        cache.loadingOlder = false;
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          const msgObj: Object | undefined = update[TdField.MESSAGE];
          const msg: string = typeof msgObj === 'string' ? msgObj : '';
          if (msg.toLowerCase().includes(ALL_LOADED_ERROR)) {
            cache.hasMore = false;
          } else {
            // 瞬时错误不熔断（保留 hasMore 可重试）；仅确定性到底/权限类错误判到底
            // 错误文案不打日志（可能含会话上下文）
            const permanent: boolean = msg.toLowerCase().includes('not found') ||
              msg.toLowerCase().includes('access');
            if (permanent) {
              cache.hasMore = false;
            }
            hilog.warn(LOG_DOMAIN, TAG, 'getChatHistory rejected: chat=%{public}s permanent=%{public}s',
              `${chatId}`, `${permanent}`);
          }
          this.notifyChanged(chatId);
          return;
        }
        // messages 结果：完整 message 数组（新→旧顺序），逐条入库（去重幂等）
        const listObj: Object | undefined = update[TdUpdate.MESSAGES];
        const list: Array<Object> = Array.isArray(listObj) ? listObj as Array<Object> : [];
        let inserted: number = 0;
        for (const item of list) {
          const message: Record<string, Object> | null = TdJson.asRecord(item);
          if (message === null) {
            continue;
          }
          if (this.insertMessage(cache, message)) {
            inserted += 1;
          }
        }
        if (list.length === 0) {
          cache.hasMore = false;
        } else if (isOlderPage && inserted === 0) {
          // 上翻返回的全部是已加载消息（from_message_id 含自身 + 去重）：到底
          cache.hasMore = false;
        }
        this.refreshOldestLoaded(cache);
        hilog.info(LOG_DOMAIN, TAG,
          'history: chat=%{public}s from=%{public}d got=%{public}d new=%{public}d total=%{public}d more=%{public}s',
          `${chatId}`, fromMessageId, list.length, inserted, cache.messages.length, `${cache.hasMore}`);
        if (snapshotLength === 0 && cache.messages.length > 0) {
          this.markViewedUpToLatest(chatId); // 首屏到达即上报已读（ChatPanel 尚未滚动的兜底）
        }
        this.notifyChanged(chatId);
      })
      .catch((reason: string): void => {
        const cache: ChatMessageCache | undefined = this.caches.get(chatId);
        if (cache !== undefined && cache.generation === generation) {
          cache.loadingOlder = false;
          this.notifyChanged(chatId);
        }
        hilog.warn(LOG_DOMAIN, TAG, 'getChatHistory timeout: chat=%{public}s', `${chatId}`);
      });
    let request: Record<string, Object> = {
      ['@type']: TdReq.GET_CHAT_HISTORY,
      'chat_id': chatId,
      'from_message_id': fromMessageId,
      'offset': 0,
      'limit': PAGE_SIZE,
      'only_local': false
    };
    const curCache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (curCache !== undefined && curCache.threadId > 0) {
      // 话题视图（F19）：1.8.63 的 getChatHistory 无线程过滤，走 searchChatMessages(topic_id)
      // （响应同为 messages 数组，解析/合并路径复用）
      const topicId: Record<string, Object> = this.forumTopicRef(curCache.threadId);
      request = {
        ['@type']: 'searchChatMessages',
        'chat_id': chatId,
        'topic_id': topicId,
        'query': '',
        'from_message_id': fromMessageId,
        'offset': 0,
        'limit': PAGE_SIZE
      };
    }
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
  }

  // ---------------- 发送 ----------------

  /**
   * 发送文本：本地占位（时钟态）→ sendMessage → 临时消息替换 → Succeeded/Failed 状态机。
   * M6-2：replyToMessageId > 0 时 sendMessage 携带 reply_to:inputMessageReplyToMessage
   * （1.8.63 schema——sendMessage 无平铺 reply_to_message_id 字段，仅 message_id 必填）。
   */
  sendText(chatId: number, text: string, replyToMessageId?: number): void {
    const trimmed: string = text.trim();
    if (chatId === 0 || trimmed.length === 0 || !this.started) {
      return;
    }
    let replyId: number = replyToMessageId === undefined ? 0 : replyToMessageId;
    // 兜底（2026-12-21）：仅对已确认消息生成 reply_to。对 yet-unsent/local 消息回复会让
    // TDLib 生成非法 reply_to 并在后续发送/启动重放时 LOG(FATAL)（上游缺陷，见 patches/0004）。
    if (replyId > 0) {
      const replyCache: ChatMessageCache | undefined = this.caches.get(chatId);
      const target: Record<string, Object> | undefined =
        replyCache === undefined ? undefined : this.findById(replyCache, replyId);
      if (target !== undefined &&
        (TdJson.asRecord(target[TdField.SENDING_STATE]) !== null || replyId <= 0)) {
        hilog.warn(LOG_DOMAIN, TAG, 'sendText: 回复目标未确认，丢弃引用 id=%{public}d', replyId);
        replyId = 0;
      }
    }
    this.localIdSeq += 1;
    const localId: number = LOCAL_ID_BASE - this.localIdSeq;
    const formatted: Record<string, Object> = { ['@type']: TdInputMessage.FORMATTED_TEXT, 'text': trimmed };
    const content: Record<string, Object> = {
      ['@type']: TdMessageContent.TEXT,
      'text': formatted
    };
    const sendingState: Record<string, Object> = { ['@type']: TdSendingState.PENDING };
    const placeholder: Record<string, Object> = {
      'id': localId,
      'chat_id': chatId,
      'is_outgoing': true,
      'date': Math.floor(Date.now() / 1000),
      'content': content,
      'sending_state': sendingState
    };
    const cache: ChatMessageCache = this.ensureCache(chatId);
    this.insertMessage(cache, placeholder);
    hilog.info(LOG_DOMAIN, TAG, 'sendText: chat=%{public}s placeholder=%{public}d', `${chatId}`, localId);

    this.actionSeq += 1;
    const extra: string = `sendMessage_${this.actionSeq}`;
    const pending: PendingSend = { chatId: chatId, localId: localId, text: trimmed };
    this.pendingSends.set(extra, pending);
    TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        this.pendingSends.delete(extra);
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          // sendMessage 被拒（网络未连/无权限等）：占位转失败态，错误透传气泡（lastCredentialsError 同思路）
          const msgObj: Object | undefined = update[TdField.MESSAGE];
          const msg: string = typeof msgObj === 'string' ? msgObj : '发送失败';
          this.markPlaceholderFailed(chatId, localId, msg);
          this.notifyChanged(chatId);
          return;
        }
        // 响应即 TDLib 临时 message（负数 id，pending 态）：占位 → 临时消息（后续 Succeeded 接管）
        const live: ChatMessageCache | undefined = this.caches.get(chatId);
        if (live === undefined) {
          return;
        }
        this.removeById(live, localId);
        const tempMessage: Record<string, Object> | null = TdJson.asRecord(update);
        if (tempMessage !== null) {
          this.insertMessage(live, tempMessage);
        }
        this.notifyChanged(chatId);
      })
      .catch((reason: string): void => {
        this.pendingSends.delete(extra);
        this.markPlaceholderFailed(chatId, localId, '发送超时');
        this.notifyChanged(chatId);
      });
    const inputContent: Record<string, Object> = {
      ['@type']: TdInputMessage.INPUT_MESSAGE_TEXT,
      'text': formatted,
      // M6-1：发送即清云端草稿（1.8.63 唯一草稿写路径——saveDraft 已被上游移除）
      'clear_draft': true
    };
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': inputContent
    };
    if (this.activeThreadId > 0 && chatId === this.activeChatId) {
      request['topic_id'] = this.forumTopicRef(this.activeThreadId);
    }
    if (replyId > 0) {
      request[TdField.REPLY_TO] = {
        '@type': TdType.INPUT_MESSAGE_REPLY_TO_MESSAGE,
        'message_id': replyId
      } as Record<string, Object>;
    }
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
  }

  /** 发送图片：本地占位 → sendPhoto → 消息确认 */
  sendPhoto(chatId: number, fileUri: string): void {
    if (chatId === 0 || !this.started || fileUri.length === 0) {
      return;
    }
    this.localIdSeq += 1;
    const localId: number = LOCAL_ID_BASE - this.localIdSeq;
    // 本地占位消息（显示为「图片发送中...」状态）
    const photoContent: Record<string, Object> = {
      ['@type']: 'messagePhoto',
      'photo': { ['@type']: 'photo', 'is_local': true, 'path': fileUri } as Record<string, Object>
    };
    const sendingState: Record<string, Object> = { ['@type']: 'messageSendingStatePending' };
    const placeholder: Record<string, Object> = {
      'id': localId,
      'chat_id': chatId,
      'is_outgoing': true,
      'date': Math.floor(Date.now() / 1000),
      'content': photoContent,
      'sending_state': sendingState
    };
    const cache: ChatMessageCache = this.ensureCache(chatId);
    this.insertMessage(cache, placeholder);
    hilog.info(LOG_DOMAIN, TAG, 'sendPhoto: chat=%{public}s file=%{private}s placeholder=%{public}d',
      `${chatId}`, fileUri, localId);

    this.actionSeq += 1;
    const extra: string = `sendPhoto_${this.actionSeq}`;
    const pending: PendingSend = { chatId: chatId, localId: localId, text: '[图片]' };
    this.pendingSends.set(extra, pending);
    TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        this.pendingSends.delete(extra);
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          const msgObj: Object | undefined = update[TdField.MESSAGE];
          const msg: string = typeof msgObj === 'string' ? msgObj : '发送失败';
          this.markPlaceholderFailed(chatId, localId, msg);
          this.notifyChanged(chatId);
          return;
        }
        const live: ChatMessageCache | undefined = this.caches.get(chatId);
        if (live === undefined) {
          return;
        }
        this.removeById(live, localId);
        const tempMessage: Record<string, Object> | null = TdJson.asRecord(update);
        if (tempMessage !== null) {
          this.insertMessage(live, tempMessage);
        }
        this.notifyChanged(chatId);
      })
      .catch((reason: string): void => {
        this.pendingSends.delete(extra);
        this.markPlaceholderFailed(chatId, localId, '发送超时');
        this.notifyChanged(chatId);
      });
    // TDLib: 发送图片用 sendMessage + inputMessagePhoto（非独立 sendPhoto 方法）
    const photoInput: Record<string, Object> = {
      ['@type']: 'inputFileLocal',
      'path': fileUri
    };
    const inputContent: Record<string, Object> = {
      ['@type']: TdInputMessage.PHOTO,
      'photo': photoInput
    };
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': inputContent
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
  }

  /** 发送文件：本地占位 → sendDocument → 消息确认 */
  sendDocument(chatId: number, fileUri: string, fileName?: string): void {
    if (chatId === 0 || !this.started || fileUri.length === 0) {
      return;
    }
    this.localIdSeq += 1;
    const localId: number = LOCAL_ID_BASE - this.localIdSeq;
    const displayName: string = fileName || fileUri.split('/').pop() || '文件';
    const docContent: Record<string, Object> = {
      ['@type']: 'messageDocument',
      'document': { ['@type']: 'document', 'file_name': displayName, 'is_local': true } as Record<string, Object>
    };
    const sendingState2: Record<string, Object> = { ['@type']: 'messageSendingStatePending' };
    const placeholder: Record<string, Object> = {
      'id': localId,
      'chat_id': chatId,
      'is_outgoing': true,
      'date': Math.floor(Date.now() / 1000),
      'content': docContent,
      'sending_state': sendingState2
    };
    const cache: ChatMessageCache = this.ensureCache(chatId);
    this.insertMessage(cache, placeholder);
    hilog.info(LOG_DOMAIN, TAG, 'sendDocument: chat=%{public}s file=%{private}s name=%{private}s placeholder=%{public}d',
      `${chatId}`, fileUri, displayName, localId);

    this.actionSeq += 1;
    const extra: string = `sendDocument_${this.actionSeq}`;
    const pending: PendingSend = { chatId: chatId, localId: localId, text: `[文件: ${displayName}]` };
    this.pendingSends.set(extra, pending);
    TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        this.pendingSends.delete(extra);
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          const msgObj: Object | undefined = update[TdField.MESSAGE];
          const msg: string = typeof msgObj === 'string' ? msgObj : '发送失败';
          this.markPlaceholderFailed(chatId, localId, msg);
          this.notifyChanged(chatId);
          return;
        }
        const live: ChatMessageCache | undefined = this.caches.get(chatId);
        if (live === undefined) {
          return;
        }
        this.removeById(live, localId);
        const tempMessage: Record<string, Object> | null = TdJson.asRecord(update);
        if (tempMessage !== null) {
          this.insertMessage(live, tempMessage);
        }
        this.notifyChanged(chatId);
      })
      .catch((reason: string): void => {
        this.pendingSends.delete(extra);
        this.markPlaceholderFailed(chatId, localId, '发送超时');
        this.notifyChanged(chatId);
      });
    // TDLib: 发送文件用 sendMessage + inputMessageDocument（非独立 sendDocument 方法）
    const docInput: Record<string, Object> = {
      ['@type']: 'inputFileLocal',
      'path': fileUri
    };
    const docContent2: Record<string, Object> = {
      ['@type']: TdInputMessage.DOCUMENT,
      'document': docInput
    };
    if (fileName && fileName.length > 0) {
      (docContent2 as Record<string, Object>)['file_name'] = fileName;
    }
    const request2: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': docContent2
    };
    request2[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request2);
  }

  /**
   * 发送投票（F05）：sendMessage + inputMessagePoll（1.8.63 无独立 sendPoll）。
   * 入参：问题、选项文本（2..10 项）、是否匿名、是否多选。
   * 与文本发送一致：乐观占位 → @extra 等待返回的 message → 替换占位；失败/超时标红。
   */
  sendPoll(chatId: number, question: string, options: Array<string>,
    anonymous: boolean, multiple: boolean): Promise<void> {
    if (chatId === 0 || question.length === 0 || options.length < 2) {
      return Promise.reject(new Error('投票参数不完整'));
    }
    this.actionSeq += 1;
    const extra: string = `sendPoll_${this.actionSeq}`;
    const pollOptions: Array<Record<string, Object>> = [];
    for (const text of options) {
      const formatted: Record<string, Object> = { ['@type']: TdInputMessage.FORMATTED_TEXT, 'text': text };
      const option: Record<string, Object> = {
        ['@type']: TdMessageContent.INPUT_POLL_OPTION,
        'text': formatted
      };
      pollOptions.push(option);
    }
    // 1.8.63：多选标记在 inputMessagePoll 自身（poll/inputMessagePoll 均有 allows_multiple_answers）；
    // type 只给 inputPollTypeRegular（inputPollType* 与读取侧 pollType* 是不同类名）
    const typeObj: Record<string, Object> = {
      ['@type']: TdType.INPUT_POLL_TYPE_REGULAR
    };
    const questionFormatted: Record<string, Object> = { ['@type']: TdInputMessage.FORMATTED_TEXT, 'text': question };
    const content: Record<string, Object> = {
      ['@type']: TdMessageContent.INPUT_POLL,
      'question': questionFormatted,
      'options': pollOptions,
      'is_anonymous': anonymous,
      'allows_multiple_answers': multiple,
      'type': typeObj
    };
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': content
    };
    request[TdField.EXTRA] = extra;
    hilog.info(LOG_DOMAIN, TAG, 'sendPoll: chat=%{public}d options=%{public}d anon=%{public}s multi=%{public}s',
      chatId, options.length, anonymous ? 'y' : 'n', multiple ? 'y' : 'n');
    return new Promise<void>((resolve: () => void, reject: (reason: Error) => void): void => {
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((update: Record<string, Object>): void => {
          const typeObj2: Object | undefined = update[TdField.TYPE];
          const type: string = typeof typeObj2 === 'string' ? typeObj2 as string : '';
          if (type === ErrorType.INVALID) {
            const msgObj: Object | undefined = update[TdField.MESSAGE];
            const msgText: string = typeof msgObj === 'string' ? msgObj : '创建投票失败';
            hilog.warn(LOG_DOMAIN, TAG, 'sendPoll rejected: %{public}s', msgText);
            reject(new Error(msgText));
            return;
          }
          const message: Record<string, Object> | null = TdJson.asRecord(update);
          const cache: ChatMessageCache = this.ensureCache(chatId);
          if (message !== null) {
            this.insertMessage(cache, message);
            this.notifyChanged(chatId);
          }
          resolve();
        })
        .catch((): void => {
          reject(new Error('发送超时'));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, 'sendPoll send failed');
        reject(new Error('发送失败'));
      }
    });
  }

  // ---------------- 定时消息（F14） ----------------

  /**
   * 定时发送文本（F14）：sendMessage + options.scheduling_state=SendAtDate。
   * 与 sendText 不同：**不做本地占位**——scheduled 消息由 TDLib/服务端持有（message.scheduling_state
   * 非空、date=0），响应即 scheduled 形态；UI 侧响应后 loadScheduled 重拉权威列表。
   */
  scheduleText(chatId: number, text: string, sendDate: number): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void): void => {
      const trimmed: string = text.trim();
      if (chatId === 0 || trimmed.length === 0 || !this.started) {
        reject(new Error('发送失败'));
        return;
      }
      const formatted: Record<string, Object> = {
        ['@type']: TdInputMessage.FORMATTED_TEXT, 'text': trimmed
      };
      const inputContent: Record<string, Object> = {
        ['@type']: TdInputMessage.INPUT_MESSAGE_TEXT, 'text': formatted
      };
      const schedState: Record<string, Object> = {
        ['@type']: TdSchedulingState.SEND_AT_DATE, 'send_date': sendDate, 'repeat_period': 0
      };
      const options: Record<string, Object> = {
        ['@type']: 'messageSendOptions', 'scheduling_state': schedState
      };
      this.actionSeq += 1;
      const extra: string = `scheduleMessage_${this.actionSeq}`;
      const request: Record<string, Object> = {
        ['@type']: TdReq.SEND_MESSAGE, 'chat_id': chatId, 'options': options,
        'input_message_content': inputContent
      };
      request[TdField.EXTRA] = extra;
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((): void => {
          this.loadScheduled(chatId);
          resolve();
        })
        .catch((): void => {
          reject(new Error('定时发送超时'));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, 'scheduleMessage send failed');
        reject(new Error('发送失败'));
      }
    });
  }

  /** F14：拉取 scheduled 列表（getChatScheduledMessages）并刷新缓存/flag/观察者 */
  loadScheduled(chatId: number): void {
    if (!this.started || chatId === 0) {
      return;
    }
    this.actionSeq += 1;
    const extra: string = `getChatScheduledMessages_${this.actionSeq}`;
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_CHAT_SCHEDULED_MESSAGES, 'chat_id': chatId
    };
    request[TdField.EXTRA] = extra;
    TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
      .then((resp: Record<string, Object>): void => {
        const msgsObj: Object | undefined = resp['messages'];
        const list: Array<Record<string, Object>> = Array.isArray(msgsObj)
          ? msgsObj as Array<Record<string, Object>> : [];
        this.scheduledCache.set(chatId, list);
        this.hasScheduledFlag.set(chatId, list.length > 0);
        this.notifyChanged(chatId);
      })
      .catch((): void => {
      });
  }

  /** F14：scheduled 列表（按 send_date 升序；scheduling_state.send_date 为展示/排序时间） */
  getScheduled(chatId: number): Array<Record<string, Object>> {
    const list: Array<Record<string, Object>> | undefined = this.scheduledCache.get(chatId);
    if (list === undefined) {
      return [];
    }
    return list.slice().sort((a: Record<string, Object>, b: Record<string, Object>): number => {
      const da: number = this.scheduledSendDateOf(a);
      const db: number = this.scheduledSendDateOf(b);
      return da - db;
    });
  }

  /** F14：会话是否存在 scheduled 消息（入口条可见性） */
  hasScheduledFlagOf(chatId: number): boolean {
    return this.hasScheduledFlag.get(chatId) === true;
  }

  /** F14：scheduled 消息的定时发送时间（scheduling_state.send_date；缺失 0） */
  scheduledSendDateOf(message: Record<string, Object>): number {
    const state: Record<string, Object> | null = TdJson.asRecord(message[TdField.SCHEDULING_STATE]);
    if (state === null) {
      return 0;
    }
    return TdJson.readNumber(state, TdField.SEND_DATE);
  }

  /** F14：立即发送（scheduling_state=null 由 TDLib 立即投递） */
  sendScheduledNow(chatId: number, messageId: number): Promise<void> {
    return this.editScheduling(chatId, messageId, null, '立即发送失败');
  }

  /** F14：修改定时时间 */
  changeScheduledTime(chatId: number, messageId: number, sendDate: number): Promise<void> {
    const state: Record<string, Object> = {
      ['@type']: TdSchedulingState.SEND_AT_DATE, 'send_date': sendDate, 'repeat_period': 0
    };
    return this.editScheduling(chatId, messageId, state, '修改定时失败');
  }

  private editScheduling(chatId: number, messageId: number,
    state: Record<string, Object> | null, errLabel: string): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void): void => {
      if (!this.started || chatId === 0 || messageId <= 0) {
        reject(new Error(errLabel));
        return;
      }
      this.actionSeq += 1;
      const extra: string = `editSched_${this.actionSeq}`;
      const request: Record<string, Object> = {
        ['@type']: TdReq.EDIT_MESSAGE_SCHEDULING_STATE,
        'chat_id': chatId, 'message_id': messageId
      };
      // scheduling_state=null（立即发送）在 tdjson 里=缺省字段（可空字段缺省即 null）
      if (state !== null) {
        request[TdField.SCHEDULING_STATE] = state;
      }
      request[TdField.EXTRA] = extra;
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((): void => {
          this.loadScheduled(chatId);
          resolve();
        })
        .catch((): void => {
          reject(new Error(errLabel));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, errLabel);
        reject(new Error('操作失败'));
      }
    });
  }

  /** F14：删除 scheduled 消息（deleteMessages revoke=true；scheduled 无投递对象） */
  deleteScheduled(chatId: number, messageId: number): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void): void => {
      if (!this.started || chatId === 0 || messageId <= 0) {
        reject(new Error('删除失败'));
        return;
      }
      this.actionSeq += 1;
      const extra: string = `delSched_${this.actionSeq}`;
      const ids: Array<number> = [messageId];
      const request: Record<string, Object> = {
        ['@type']: TdReq.DELETE_MESSAGES, 'chat_id': chatId,
        'message_ids': ids, 'revoke': true
      };
      request[TdField.EXTRA] = extra;
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((): void => {
          this.loadScheduled(chatId);
          resolve();
        })
        .catch((): void => {
          reject(new Error('删除失败'));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, 'deleteScheduled send failed');
        reject(new Error('删除失败'));
      }
    });
  }

  /** F14：编辑 scheduled 文本（editMessageText 对 scheduled id 同样适用） */
  editScheduledText(chatId: number, messageId: number, text: string): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void): void => {
      const trimmed: string = text.trim();
      if (!this.started || chatId === 0 || messageId <= 0 || trimmed.length === 0) {
        reject(new Error('编辑失败'));
        return;
      }
      const formatted: Record<string, Object> = {
        ['@type']: TdInputMessage.FORMATTED_TEXT, 'text': trimmed
      };
      const inputContent: Record<string, Object> = {
        ['@type']: TdInputMessage.INPUT_MESSAGE_TEXT, 'text': formatted
      };
      this.actionSeq += 1;
      const extra: string = `editSchedText_${this.actionSeq}`;
      const request: Record<string, Object> = {
        ['@type']: TdReq.EDIT_MESSAGE_TEXT, 'chat_id': chatId,
        'message_id': messageId, 'input_message_content': inputContent
      };
      request[TdField.EXTRA] = extra;
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((): void => {
          this.loadScheduled(chatId);
          resolve();
        })
        .catch((): void => {
          reject(new Error('编辑失败'));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, 'editScheduledText send failed');
        reject(new Error('编辑失败'));
      }
    });
  }

  // ---------------- 消息操作（M6-2） ----------------

  /**
   * 删除消息：乐观移除本地缓存（updateDeleteMessages 到达再确认，幂等）+ deleteMessages 请求。
   * revoke=true 双端删除（私聊/管理员场景；服务端拒绝时静默——错误含会话上下文不打日志）。
   */
  deleteMessages(chatId: number, messageIds: Array<number>, revoke: boolean): void {
    if (chatId === 0 || messageIds.length === 0 || !this.started) {
      return;
    }
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache !== undefined) {
      let removed: number = 0;
      for (const id of messageIds) {
        if (this.removeById(cache, id)) {
          removed += 1;
        }
      }
      if (removed > 0) {
        this.notifyChanged(chatId);
      }
    }
    const request: Record<string, Object> = {
      ['@type']: TdReq.DELETE_MESSAGES,
      'chat_id': chatId,
      'message_ids': messageIds,
      'revoke': revoke
    };
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'deleteMessages: chat=%{public}s count=%{public}d revoke=%{public}s',
      `${chatId}`, messageIds.length, `${revoke}`);
  }

  /** 本地缓存查询（引用条/跳转用；未加载返回 null） */
  getMessageById(chatId: number, messageId: number): Record<string, Object> | null {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return null;
    }
    const found: Record<string, Object> | undefined = this.findById(cache, messageId);
    return found === undefined ? null : found;
  }

  /**
   * 补拉单条消息（引用条源消息不在缓存时）：getMessage → 入库（幂等）→ 通知重建。
   * 结果为 error（消息已被删等）时静默——引用条保持「加载中…」降级文案由 UI 侧兜底。
   */
  fetchMessage(chatId: number, messageId: number): void {
    if (chatId === 0 || messageId === 0 || !this.started) {
      return;
    }
    if (this.getMessageById(chatId, messageId) !== null) {
      return;
    }
    this.actionSeq += 1;
    const extra: string = `getMessage_${this.actionSeq}`;
    TdUpdateRouter.getInstance().waitForExtra(extra, HISTORY_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        if (this.readChatId(update) !== chatId) {
          return; // error 响应（chat_id 缺失）或迟到的异会话响应：丢弃
        }
        const cache: ChatMessageCache | undefined = this.caches.get(chatId);
        if (cache === undefined) {
          return;
        }
        if (this.insertMessage(cache, update)) {
          this.notifyChanged(chatId);
        }
      })
      .catch((reason: string): void => {
        // 超时/失败静默：引用条预览保持降级文案
      });
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_MESSAGE,
      'chat_id': chatId,
      'message_id': messageId
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
  }

  /**
   * 加载目标消息上下文窗口（跳转定位用，M6-2 引用条跳转 / M6-5 搜索跳转共用）：
   * getChatHistory(from_message_id=目标id, offset=-15, limit=40)——1.8.63 schema 注释：
   * offset 取 -99..-1 且 limit ≥ |offset| 时返回「含 from_message_id 在内的附近消息」窗口。
   * 结果合并入缓存（幂等去重），不重置上翻游标（窗口内更旧消息自然刷新 oldestLoadedId）。
   */
  loadAroundMessage(chatId: number, messageId: number): void {
    if (chatId === 0 || messageId <= 0 || !this.started) {
      return;
    }
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    this.actionSeq += 1;
    const extra: string = `historyAround_${this.actionSeq}`;
    const generation: number = cache.generation;
    TdUpdateRouter.getInstance().waitForExtra(extra, HISTORY_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        const live: ChatMessageCache | undefined = this.caches.get(chatId);
        if (live === undefined || live.generation !== generation) {
          return;
        }
        const typeObj: Object | undefined = update[TdField.TYPE];
        const type: string = typeof typeObj === 'string' ? typeObj as string : '';
        if (type === ErrorType.INVALID) {
          return; // 目标消息不可达（已删除/权限）：静默，UI 跳转保持现状
        }
        const listObj: Object | undefined = update[TdUpdate.MESSAGES];
        const list: Array<Object> = Array.isArray(listObj) ? listObj as Array<Object> : [];
        for (const item of list) {
          const message: Record<string, Object> | null = TdJson.asRecord(item);
          if (message !== null) {
            this.insertMessage(live, message);
          }
        }
        this.refreshOldestLoaded(live);
        this.notifyChanged(chatId);
        hilog.info(LOG_DOMAIN, TAG, 'historyAround: chat=%{public}s target=%{public}d got=%{public}d',
          `${chatId}`, messageId, list.length);
      })
      .catch((reason: string): void => {
        // 超时静默
      });
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_CHAT_HISTORY,
      'chat_id': chatId,
      'from_message_id': messageId,
      'offset': -JUMP_CONTEXT_BEFORE,
      'limit': JUMP_CONTEXT_LIMIT,
      'only_local': false
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
  }

  /**
   * 编辑已发文本消息（M6-3）：editMessageText —— 成功结果 message 经 updateMessageContent
   * 消息刷新（1.8.63 editMessage* 的响应 message 不走 updateNewMessage；编辑内容更新由
   * updateMessageContent 驱动，本方法不重复入库，仅透传错误给调用方 toast）。
   * 返回 Promise<null>：成功 resolve；失败 reject(TDLib error.message)。
   */
  editMessageText(chatId: number, messageId: number, text: string): Promise<void> {
    const trimmed: string = text.trim();
    if (chatId === 0 || messageId === 0 || trimmed.length === 0 || !this.started) {
      return Promise.resolve();
    }
    this.actionSeq += 1;
    const extra: string = `editMessageText_${this.actionSeq}`;
    const promise: Promise<void> = this.waitRequestResult(extra, `editMessageText: chat=${`${chatId}`} id=${`${messageId}`}`);
    const formatted: Record<string, Object> = { ['@type']: TdInputMessage.FORMATTED_TEXT, 'text': trimmed };
    const inputContent: Record<string, Object> = {
      ['@type']: TdInputMessage.INPUT_MESSAGE_TEXT,
      'text': formatted
    };
    const request: Record<string, Object> = {
      ['@type']: TdReq.EDIT_MESSAGE_TEXT,
      'chat_id': chatId,
      'message_id': messageId,
      'input_message_content': inputContent
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
    return promise;
  }

  /**
   * 编辑媒体消息 caption（M6-3）：showAbove 从原消息 content 透传
   * （editMessageCaption 必填字段，漏传会把原上方 caption 强制移回媒体下方）。
   */
  editMessageCaption(chatId: number, messageId: number, caption: string, showAbove: boolean): Promise<void> {
    if (chatId === 0 || messageId === 0 || !this.started) {
      return Promise.resolve();
    }
    this.actionSeq += 1;
    const extra: string = `editMessageCaption_${this.actionSeq}`;
    const promise: Promise<void> = this.waitRequestResult(extra, `editMessageCaption: chat=${`${chatId}`} id=${`${messageId}`}`);
    const formatted: Record<string, Object> = { ['@type']: TdInputMessage.FORMATTED_TEXT, 'text': caption.trim() };
    const request: Record<string, Object> = {
      ['@type']: TdReq.EDIT_MESSAGE_CAPTION,
      'chat_id': chatId,
      'message_id': messageId,
      'caption': formatted,
      'show_caption_above_media': showAbove
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
    return promise;
  }

  /**
   * 转发消息（M6-3）：send_copy=false 保留来源（「转发的消息」标签由 forward_info 驱动）、
   * remove_caption=false 保留 caption；topic_id/options 可空缺省。
   */
  forwardMessages(toChatId: number, fromChatId: number, messageIds: Array<number>): void {
    if (toChatId === 0 || fromChatId === 0 || messageIds.length === 0 || !this.started) {
      return;
    }
    const request: Record<string, Object> = {
      ['@type']: TdReq.FORWARD_MESSAGES,
      'chat_id': toChatId,
      'from_chat_id': fromChatId,
      'message_ids': messageIds,
      'send_copy': false,
      'remove_caption': false
    };
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'forwardMessages: to=%{public}s from=%{public}s count=%{public}d',
      `${toChatId}`, `${fromChatId}`, messageIds.length);
  }

  /**
   * 举报消息（1.8.63 统一 reportChat）：首调 option_id/text 传空，按响应三态驱动二次调用——
   * reportChatResultOptionRequired 出原因列表；TextRequired 补说明（is_optional 可空）；
   * Ok 即完成。返回响应原始对象，error reject(message)。
   */
  reportChat(chatId: number, messageIds: Array<number>, optionId: string, text: string): Promise<Record<string, Object>> {
    return this.requestRecord(TdReq.REPORT_CHAT, (extra: string): Record<string, Object> => {
      const request: Record<string, Object> = {
        ['@type']: TdReq.REPORT_CHAT,
        'chat_id': chatId,
        'option_id': optionId,
        'message_ids': messageIds,
        'text': text
      };
      request[TdField.EXTRA] = extra;
      return request;
    }, `reportChat: chat=${`${chatId}`} count=${messageIds.length}`);
  }

  /**
   * 文本翻译（1.8.63 translateText）：返回 formattedText 原始对象（text 字段为译文）。
   * tone 必填，无语调传空串。
   */
  translateText(text: string, toLanguageCode: string, tone: string = ''): Promise<Record<string, Object>> {
    const formatted: Record<string, Object> = {
      ['@type']: TdInputMessage.FORMATTED_TEXT,
      'text': text,
      'entities': new Array<Object>()
    };
    return this.requestRecord(TdReq.TRANSLATE_TEXT, (extra: string): Record<string, Object> => {
      const request: Record<string, Object> = {
        ['@type']: TdReq.TRANSLATE_TEXT,
        'text': formatted,
        'to_language_code': toLanguageCode,
        // tone：官方语义为「语气」（正式/随意等），空串 = 默认语气。
        // 客户端暂不暴露 UI（取值集合未在 1.8.63 schema 注释中给出，避免传错值被服务端拒）
        'tone': tone
      };
      request[TdField.EXTRA] = extra;
      return request;
    }, `translateText: to=${toLanguageCode} len=${text.length}`);
  }

  /** 消息已读时间（1.8.63 getMessageReadDate）：返回 MessageReadDate 原始对象 */
  getMessageReadDate(chatId: number, messageId: number): Promise<Record<string, Object>> {
    return this.requestRecord(TdReq.GET_MESSAGE_READ_DATE, (extra: string): Record<string, Object> => {
      const request: Record<string, Object> = {
        ['@type']: TdReq.GET_MESSAGE_READ_DATE,
        'chat_id': chatId,
        'message_id': messageId
      };
      request[TdField.EXTRA] = extra;
      return request;
    }, `getMessageReadDate: chat=${`${chatId}`} id=${`${messageId}`}`);
  }

  /** @extra 请求 → 原始结果对象（正常 resolve 响应本身；error reject(message)；超时 reject('操作超时')） */
  /**
   * 发送圆形视频（F09）：inputMessageVideoNote（video_note.video = inputFileLocal）。
   * 暂无录制入口，仅提供 API（调试/后续录制流程复用）。
   */
  sendVideoNote(chatId: number, path: string, thumbPath: string, durationSeconds: number, lengthPx: number): Promise<void> {
    if (chatId === 0 || path.length === 0) {
      return Promise.reject(new Error('参数缺失'));
    }
    this.actionSeq += 1;
    const extra: string = `sendVideoNote_${this.actionSeq}`;
    const content: Record<string, Object> = {
      ['@type']: 'inputMessageVideoNote',
      'video_note': { ['@type']: 'inputFileLocal', 'path': path } as Record<string, Object>,
      'duration': durationSeconds,
      'length': lengthPx
    };
    if (thumbPath.length > 0) {
      content['thumbnail'] = {
        ['@type']: 'inputThumbnail',
        'thumbnail': { ['@type']: 'inputFileLocal', 'path': thumbPath } as Record<string, Object>,
        'width': 40,
        'height': 40
      } as Record<string, Object>;
    }
    const request: Record<string, Object> = {
      ['@type']: 'sendMessage',
      'chat_id': chatId,
      'input_message_content': content
    };
    request[TdField.EXTRA] = extra;
    hilog.info(LOG_DOMAIN, TAG, 'sendVideoNote: chat=%{public}d dur=%{public}d len=%{public}d',
      chatId, durationSeconds, lengthPx);
    return new Promise<void>((resolve: () => void, reject: (reason: Error) => void): void => {
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((update: Record<string, Object>): void => {
          const typeObj: Object | undefined = update[TdField.TYPE];
          const type: string = typeof typeObj === 'string' ? typeObj as string : '';
          if (type === ErrorType.INVALID) {
            const msgObj: Object | undefined = update[TdField.MESSAGE];
            const msgText: string = typeof msgObj === 'string' ? msgObj : '发送失败';
            hilog.warn(LOG_DOMAIN, TAG, 'sendVideoNote rejected: %{public}s', msgText);
            reject(new Error(msgText));
            return;
          }
          const cache: ChatMessageCache = this.ensureCache(chatId);
          this.insertMessage(cache, update[TdField.MESSAGE] as Record<string, Object>);
          this.notifyChanged(chatId);
          resolve();
        })
        .catch((): void => {
          reject(new Error('发送超时'));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, 'sendVideoNote send failed');
        reject(new Error('发送失败'));
      }
    });
  }

  /**
   * 发送相册（F08）：sendMessageAlbum + inputMessagePhoto[]（一次请求生成同 media_album_id 的多条消息）。
   * 响应为 { @type: 'messages', total_count, messages: [...] }，逐条插入缓存。
   */
  sendPhotoAlbum(chatId: number, paths: Array<string>): Promise<void> {
    if (chatId === 0 || paths.length < 2) {
      return Promise.reject(new Error('相册至少需要两张图片'));
    }
    this.actionSeq += 1;
    const extra: string = `sendAlbum_${this.actionSeq}`;
    const contents: Array<Record<string, Object>> = [];
    for (const path of paths) {
      const file: Record<string, Object> = { ['@type']: 'inputFileLocal', 'path': path };
      // 写入侧类名是 inputMessagePhoto（messagePhoto 是读取侧，混用会报 Unknown class）
      const content: Record<string, Object> = {
        ['@type']: 'inputMessagePhoto',
        'photo': file,
        'thumbnail': { ['@type']: 'inputThumbnail' } as Record<string, Object>
      };
      contents.push(content);
    }
    const request: Record<string, Object> = {
      ['@type']: 'sendMessageAlbum',
      'chat_id': chatId,
      'input_message_contents': contents
    };
    request[TdField.EXTRA] = extra;
    hilog.info(LOG_DOMAIN, TAG, 'sendPhotoAlbum: chat=%{public}d count=%{public}d', chatId, paths.length);
    return new Promise<void>((resolve: () => void, reject: (reason: Error) => void): void => {
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((update: Record<string, Object>): void => {
          const typeObj: Object | undefined = update[TdField.TYPE];
          const type: string = typeof typeObj === 'string' ? typeObj as string : '';
          if (type === ErrorType.INVALID) {
            const msgObj: Object | undefined = update[TdField.MESSAGE];
            const msgText: string = typeof msgObj === 'string' ? msgObj : '相册发送失败';
            hilog.warn(LOG_DOMAIN, TAG, 'sendPhotoAlbum rejected: %{public}s', msgText);
            reject(new Error(msgText));
            return;
          }
          const rawMessages: Object | undefined = update['messages'];
          const cache: ChatMessageCache = this.ensureCache(chatId);
          if (Array.isArray(rawMessages)) {
            for (const raw of rawMessages as Array<Object>) {
              const message: Record<string, Object> | null = TdJson.asRecord(raw);
              if (message !== null) {
                this.insertMessage(cache, message);
              }
            }
            this.notifyChanged(chatId);
          }
          resolve();
        })
        .catch((): void => {
          reject(new Error('发送超时'));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, 'sendMessageAlbum send failed');
        reject(new Error('发送失败'));
      }
    });
  }

  /**
   * 发送位置（F06）：sendMessage + inputMessageLocation{location{latitude,longitude},live_period}。
   * 静态位置 live_period=0；实时位置需配 expires_in/updateLiveLocation，本期只发静态点。
   */
  sendLocation(chatId: number, latitude: number, longitude: number): Promise<void> {
    if (chatId === 0) {
      return Promise.reject(new Error('会话无效'));
    }
    const location: Record<string, Object> = {
      'latitude': latitude,
      'longitude': longitude,
      'horizontal_accuracy': 0
    };
    const content: Record<string, Object> = {
      ['@type']: TdMessageContent.INPUT_LOCATION,
      'location': location,
      'live_period': 0
    };
    return this.sendRawContent(chatId, content, 'sendLocation');
  }

  /** 发送联系人（F06）：sendMessage + inputMessageContact{contact{phone_number,first_name,last_name}} */
  sendContact(chatId: number, phone: string, firstName: string, lastName: string): Promise<void> {
    if (chatId === 0 || phone.length === 0) {
      return Promise.reject(new Error('联系人参数不完整'));
    }
    const contact: Record<string, Object> = {
      'phone_number': phone,
      'first_name': firstName,
      'last_name': lastName,
      'vcard': ''
    };
    const content: Record<string, Object> = {
      ['@type']: TdMessageContent.INPUT_CONTACT,
      'contact': contact
    };
    return this.sendRawContent(chatId, content, 'sendContact');
  }

  /** 通用 sendMessage 包装（位置/联系人复用）：@extra 等回 message 后插入缓存并通知 */
  private sendRawContent(chatId: number, content: Record<string, Object>, logLabel: string): Promise<void> {
    this.actionSeq += 1;
    const extra: string = `${logLabel}_${this.actionSeq}`;
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEND_MESSAGE,
      'chat_id': chatId,
      'input_message_content': content
    };
    request[TdField.EXTRA] = extra;
    hilog.info(LOG_DOMAIN, TAG, '%{public}s: chat=%{public}d', logLabel, chatId);
    return new Promise<void>((resolve: () => void, reject: (reason: Error) => void): void => {
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((update: Record<string, Object>): void => {
          const typeObj: Object | undefined = update[TdField.TYPE];
          const type: string = typeof typeObj === 'string' ? typeObj as string : '';
          if (type === ErrorType.INVALID) {
            const msgObj: Object | undefined = update[TdField.MESSAGE];
            const msgText: string = typeof msgObj === 'string' ? msgObj : '发送失败';
            hilog.warn(LOG_DOMAIN, TAG, '%{public}s rejected: %{public}s', logLabel, msgText);
            reject(new Error(msgText));
            return;
          }
          const message: Record<string, Object> | null = TdJson.asRecord(update);
          if (message !== null) {
            const cache: ChatMessageCache = this.ensureCache(chatId);
            this.insertMessage(cache, message);
            this.notifyChanged(chatId);
          }
          resolve();
        })
        .catch((): void => {
          reject(new Error('发送超时'));
        });
      try {
        TdClient.getInstance().send(request);
      } catch (err) {
        TdUpdateRouter.getInstance().rejectExtra(extra, `${logLabel} send failed`);
        reject(new Error('发送失败'));
      }
    });
  }

  /**
   * 投票提交（F05）：setPollAnswer(poll_id, option_ids)；option_ids 空数组 = 收回投票。
   * 结果不入本地缓存——TDLib 推 updateMessageContent，气泡按 pollKey 重建。
   */
  votePoll(chatId: number, messageId: number, pollId: string, optionIds: Array<number>): Promise<void> {
    if (messageId === 0) {
      return Promise.resolve();
    }
    return this.requestRecord(TdReq.SET_POLL_ANSWER, (extra: string): Record<string, Object> => {
      const request: Record<string, Object> = {
        ['@type']: TdReq.SET_POLL_ANSWER,
        'chat_id': chatId,
        'message_id': messageId,
        'poll_id': pollId,
        'option_ids': optionIds,
        '@extra': extra
      };
      return request;
    }, `votePoll chat=${chatId} msg=${messageId} poll=${pollId} n=${optionIds.length}`).then((): void => {
    });
  }

  /**
   * 内联键盘按钮回传（F12）：getCallbackQueryAnswer(chat_id, message_id, callbackQueryPayloadData{data})。
   * data 为 bytes 的 base64 字符串，**原样回传**（decode/再 encode 会破坏二进制 payload）。
   * 应答 callbackQueryAnswer{ text, url, show_alert } 交调用方决定展示方式。
   */
  callbackQuery(chatId: number, messageId: number, dataBase64: string): Promise<CallbackAnswer> {
    return this.requestRecord(TdReq.GET_CALLBACK_QUERY_ANSWER, (extra: string): Record<string, Object> => {
      const payload: Record<string, Object> = {
        ['@type']: 'callbackQueryPayloadData',
        'data': dataBase64
      };
      const request: Record<string, Object> = {
        ['@type']: TdReq.GET_CALLBACK_QUERY_ANSWER,
        'chat_id': chatId,
        'message_id': messageId,
        'payload': payload,
        '@extra': extra
      };
      return request;
    }, `callbackQuery chat=${chatId} msg=${messageId} bytes=${dataBase64.length}`).then(
      (answer: Record<string, Object>): CallbackAnswer => {
        const result: CallbackAnswer = new CallbackAnswer();
        const textObj: Object | undefined = answer['text'];
        result.text = typeof textObj === 'string' ? textObj : '';
        const urlObj: Object | undefined = answer['url'];
        result.url = typeof urlObj === 'string' ? urlObj : '';
        result.showAlert = answer['show_alert'] === true;
        return result;
      });
  }

  /**
   * F13 语音转写：请求识别当前语音/圆形视频消息。
   * 结果不由本调用返回（TDLib 异步推 updateMessageContent），
   * 消费侧从 voiceNote.speech_recognition_result 读 transcriptState/transcript。
   */
  recognizeSpeech(chatId: number, messageId: number): Promise<void> {
    if (chatId === 0 || messageId <= 0) {
      return Promise.reject(new Error('参数缺失'));
    }
    return this.requestRecord(TdReq.RECOGNIZE_SPEECH, (extra: string): Record<string, Object> => {
      const request: Record<string, Object> = {
        ['@type']: TdReq.RECOGNIZE_SPEECH,
        'chat_id': chatId,
        'message_id': messageId
      };
      request[TdField.EXTRA] = extra;
      return request;
    }, `recognizeSpeech: chat=${`${chatId}`} id=${`${messageId}`}`)
      .then((): void => {
      });
  }

  /** F23：缓存里的编辑可用性（null = 还没查过，调用方用兜底估算） */
  canEditOf(chatId: number, messageId: number): boolean | null {
    const key: string = `${chatId}:${messageId}`;
    const hit: boolean | undefined = this.canEditCache.get(key);
    return hit === undefined ? null : hit;
  }

  /**
   * F23：拉取消息属性刷新 can_be_edited（同一 message 只发一次请求）。
   * 失败静默（保持兜底估算），不阻塞气泡渲染。
   */
  fetchCanEdit(chatId: number, messageId: number): void {
    if (chatId === 0 || messageId <= 0 || !this.started) {
      return;
    }
    const key: string = `${chatId}:${messageId}`;
    if (this.canEditCache.has(key) || this.canEditInflight.has(key)) {
      return;
    }
    this.canEditInflight.add(key);
    this.requestRecord(TdReq.GET_MESSAGE_PROPERTIES, (extra: string): Record<string, Object> => {
      const request: Record<string, Object> = {
        ['@type']: TdReq.GET_MESSAGE_PROPERTIES,
        'chat_id': chatId,
        'message_id': messageId,
        'only_local': false
      };
      request[TdField.EXTRA] = extra;
      return request;
    }, `getMessageProperties: chat=${`${chatId}`} id=${`${messageId}`}`)
      .then((props: Record<string, Object>): void => {
        this.canEditInflight.delete(key);
        const flag: Object | undefined = props[TdField.CAN_BE_EDITED];
        if (typeof flag !== 'boolean') {
          return;
        }
        this.canEditCache.set(key, flag as boolean);
        this.notifyChanged(chatId);
      })
      .catch((): void => {
        this.canEditInflight.delete(key);
      });
  }

  private requestRecord(reqType: string, build: (extra: string) => Record<string, Object>,
    logLabel: string): Promise<Record<string, Object>> {
    if (!this.started) {
      const empty: Record<string, Object> = {};
      return Promise.resolve(empty);
    }
    this.actionSeq += 1;
    const extra: string = `${reqType}_${this.actionSeq}`;
    const promise: Promise<Record<string, Object>> = new Promise<Record<string, Object>>(
      (resolve: (value: Record<string, Object>) => void, reject: (reason: string) => void): void => {
        TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
          .then((update: Record<string, Object>): void => {
            const typeObj: Object | undefined = update[TdField.TYPE];
            const type: string = typeof typeObj === 'string' ? typeObj as string : '';
            if (type === ErrorType.INVALID) {
              const msgObj: Object | undefined = update[TdField.MESSAGE];
              const msgText: string = typeof msgObj === 'string' ? msgObj : '操作失败';
              hilog.warn(LOG_DOMAIN, TAG, '%{public}s rejected: %{public}s', logLabel, msgText);
              reject(msgText);
              return;
            }
            hilog.info(LOG_DOMAIN, TAG, '%{public}s ok', logLabel);
            resolve(update);
          })
          .catch((): void => {
            reject('操作超时');
          });
      });
    try {
      TdClient.getInstance().send(build(extra));
    } catch (err) {
      TdUpdateRouter.getInstance().rejectExtra(extra, `${reqType} send failed`);
      hilog.error(LOG_DOMAIN, TAG, '%{public}s send failed: %{private}s', logLabel, JSON.stringify(err));
    }
    return promise;
  }

  /**
   * @extra 请求结果 → Promise<void>：error 响应 reject(error.message)、正常响应 resolve；
   * 超时 reject('超时')。日志仅记动作与 id（不落内容）。
   */
  private waitRequestResult(extra: string, logLabel: string): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (reason: string) => void): void => {
      TdUpdateRouter.getInstance().waitForExtra(extra, SEND_TIMEOUT_MS)
        .then((update: Record<string, Object>): void => {
          const typeObj: Object | undefined = update[TdField.TYPE];
          const type: string = typeof typeObj === 'string' ? typeObj as string : '';
          if (type === ErrorType.INVALID) {
            const msgObj: Object | undefined = update[TdField.MESSAGE];
            const msg: string = typeof msgObj === 'string' ? msgObj : '操作失败';
            hilog.warn(LOG_DOMAIN, TAG, '%{public}s rejected', logLabel);
            reject(msg);
            return;
          }
          hilog.info(LOG_DOMAIN, TAG, '%{public}s ok', logLabel);
          resolve();
        })
        .catch((reason: string): void => {
          reject('操作超时');
        });
    });
  }

  /**
   * 会话内搜索（M6-5）：searchChatMessages（filter 空集 = 全类型）→ foundChatMessages.messages。
   * 结果不入库（点击跳转时 loadAroundMessage 按需拉上下文）；error/超时 resolve 空数组。
   */
  searchInChat(chatId: number, query: string): Promise<Array<Record<string, Object>>> {
    const trimmed: string = query.trim();
    const empty: Array<Record<string, Object>> = new Array<Record<string, Object>>();
    if (chatId === 0 || trimmed.length === 0 || !this.started) {
      return Promise.resolve(empty);
    }
    this.actionSeq += 1;
    const extra: string = `searchChatMessages_${this.actionSeq}`;
    const promise: Promise<Array<Record<string, Object>>> = new Promise<Array<Record<string, Object>>>(
      (resolve: (messages: Array<Record<string, Object>>) => void): void => {
        TdUpdateRouter.getInstance().waitForExtra(extra, HISTORY_TIMEOUT_MS)
          .then((update: Record<string, Object>): void => {
            const typeObj: Object | undefined = update[TdField.TYPE];
            const type: string = typeof typeObj === 'string' ? typeObj : '';
            if (type === ErrorType.INVALID) {
              resolve(empty);
              return;
            }
            const messagesObj: Object | undefined = update[TdUpdate.MESSAGES];
            const list: Array<Object> = Array.isArray(messagesObj) ? messagesObj as Array<Object> : [];
            const messages: Array<Record<string, Object>> = new Array<Record<string, Object>>();
            for (const item of list) {
              const message: Record<string, Object> | null = TdJson.asRecord(item);
              if (message !== null) {
                messages.push(message);
              }
            }
            hilog.info(LOG_DOMAIN, TAG, 'searchInChat: chat=%{public}s hits=%{public}d', `${chatId}`, messages.length);
            resolve(messages);
          })
          .catch((reason: string): void => {
            resolve(empty);
          });
      });
    const filter: Record<string, Object> = { ['@type']: TdType.SEARCH_MESSAGES_FILTER_EMPTY };
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEARCH_CHAT_MESSAGES,
      'chat_id': chatId,
      'query': trimmed,
      'from_message_id': 0,
      'offset': 0,
      'limit': SEARCH_RESULT_LIMIT,
      'filter': filter
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
    return promise;
  }

  /** 失败重试：删除失败占位（本地 + TDLib）后按原文重发 */
  retrySend(chatId: number, messageId: number): void {    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    const message: Record<string, Object> | undefined = this.findById(cache, messageId);
    if (message === undefined) {
      return;
    }
    const text: string = this.extractText(message);
    if (text.length === 0) {
      return;
    }
    const ids: Array<number> = [messageId];
    const deleteRequest: Record<string, Object> = {
      ['@type']: TdReq.DELETE_MESSAGES,
      'chat_id': chatId,
      'message_ids': ids,
      'revoke': false
    };
    TdClient.getInstance().send(deleteRequest);
    this.removeById(cache, messageId);
    this.notifyChanged(chatId);
    this.sendText(chatId, text);
  }

  // ---------------- 更新处理 ----------------

  /** updateNewMessage：新消息入库（未读/列表联动由 TDLib 的 updateChatReadInbox/updateChatLastMessage 交给 ChatListStore） */
  private handleNewMessage(message: Record<string, Object> | null): void {
    if (message === null) {
      return;
    }
    const chatId: number = this.readChatId(message);
    // F14：scheduled 消息隔离——带 scheduling_state 的新消息不入正常历史 cache
    // （否则污染消息流/未读联动），进 scheduledCache 供定时面板渲染；
    // 到时后的真消息 scheduling_state=null，走下方常规插入路径
    const schedObj: Object | undefined = message[TdField.SCHEDULING_STATE];
    if (schedObj !== undefined && schedObj !== null) {
      const list: Array<Record<string, Object>> = this.scheduledCache.get(chatId) ?? [];
      const sid: number = TdJson.readNumber(message, TdField.ID);
      // 同 id 已存在 → 替换（editMessageSchedulingState 的 updateNewMessage 携新 send_date）
      let replaced: boolean = false;
      for (let i: number = 0; i < list.length; i++) {
        if (TdJson.readNumber(list[i], TdField.ID) === sid) {
          list[i] = message;
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        list.push(message);
      }
      this.scheduledCache.set(chatId, list);
      this.hasScheduledFlag.set(chatId, true);
      this.notifyChanged(chatId);
      return;
    }
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return; // 非缓存会话：不入库（重激活时重拉首屏补齐）
    }
    const id: number = TdJson.readNumber(message, TdField.ID);
    // F19：话题视图只收本话题消息——forum 群其他话题的新消息不得混入
    // （修复「General 视图多渲染 1 条他话题消息」：updateNewMessage 无话题过滤）
    if (this.isForeignTopic(cache, message)) {
      hilog.info(LOG_DOMAIN, TAG, 'drop topic msg: chat=%{public}s topic=%{public}d active=%{public}d',
        `${chatId}`, this.messageTopicId(message), cache.threadId);
      return;
    }
    // 发送的临时消息先于 sendMessage 响应到达：先消费同文本未决占位，消除双气泡窗口
    if (id < 0 && message[TdField.IS_OUTGOING] === true) {
      this.consumePendingPlaceholder(chatId, this.extractText(message));
    }
    this.insertMessage(cache, message);
    this.notifyChanged(chatId);
  }

  /**
   * F14：scheduled 消息隔离进 scheduledCache（不入正常历史）。
   * 同一性：id 或 send_date 匹配即替换——TDLib 对定时创建会先后发 updateNewMessage 与
   * updateMessageSendSucceeded（两路径 id 不同），按 id 去重会产生双条目。
   */
  private isolateScheduled(chatId: number, message: Record<string, Object>): void {
    const list: Array<Record<string, Object>> = this.scheduledCache.get(chatId) ?? [];
    const sid: number = TdJson.readNumber(message, TdField.ID);
    const sd: number = this.scheduledSendDateOf(message);
    let replaced: boolean = false;
    for (let i: number = 0; i < list.length; i++) {
      const sameId: boolean = TdJson.readNumber(list[i], TdField.ID) === sid;
      const sameDate: boolean = this.scheduledSendDateOf(list[i]) === sd && sd > 0;
      if (sameId || sameDate) {
        list[i] = message;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      list.push(message);
    }
    this.scheduledCache.set(chatId, list);
    this.hasScheduledFlag.set(chatId, true);
    this.notifyChanged(chatId);
  }

  /** updateMessageSendSucceeded / updateMessageSendFailed：old_message_id 移除 + 结果 message 入库 */
  private handleSendSettled(update: Record<string, Object>, succeeded: boolean): void {
    const message: Record<string, Object> | null = TdJson.readRecord(update, TdField.MESSAGE);
    if (message === null) {
      return;
    }
    // F14：scheduled 消息的 settle 结果（TDLib 对定时创建也发 SendSucceeded）不入正常历史
    // cache——隔离进 scheduledCache（与 handleNewMessage 同语义），否则普通流出现定时气泡
    const schedObj: Object | undefined = message[TdField.SCHEDULING_STATE];
    if (schedObj !== undefined && schedObj !== null) {
      this.isolateScheduled(this.readChatId(message), message);
      return;
    }
    const chatId: number = this.readChatId(message);
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    // F19：话题视图过滤（他话题的发送结果不入本话题缓存；占位随话题切换已整体重置）
    if (this.isForeignTopic(cache, message)) {
      return;
    }
    const oldId: number = TdJson.readNumber(update, TdField.OLD_MESSAGE_ID);
    this.removeById(cache, oldId);
    this.insertMessage(cache, message);
    hilog.info(LOG_DOMAIN, TAG, 'sendSettled: chat=%{public}s old=%{public}d ok=%{public}s',
      `${chatId}`, oldId, `${succeeded}`);
    this.notifyChanged(chatId);
  }

  /** sendMessage 被拒/超时：本地占位转失败态（保留原 id，气泡显示错误与重试） */
  private markPlaceholderFailed(chatId: number, localId: number, errorText: string): void {
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache === undefined) {
      return;
    }
    const message: Record<string, Object> | undefined = this.findById(cache, localId);
    if (message === undefined) {
      return;
    }
    const errorObj: Record<string, Object> = { ['@type']: ErrorType.INVALID, 'message': errorText };
    const failedState: Record<string, Object> = {
      ['@type']: TdSendingState.FAILED,
      'error': errorObj,
      'can_retry': true
    };
    message[TdField.SENDING_STATE] = failedState;
  }

  /** 临时消息（id<0）先到时按 chatId+文本 消费未决占位；只消费占位本身，登记项留给响应兜底（幂等） */
  private consumePendingPlaceholder(chatId: number, text: string): void {
    if (text.length === 0) {
      return;
    }
    const entries: Array<string> = [];
    this.pendingSends.forEach((pending: PendingSend, extra: string): void => {
      if (pending.chatId === chatId && pending.text === text) {
        entries.push(extra);
      }
    });
    if (entries.length === 0) {
      return;
    }
    const first: PendingSend | undefined = this.pendingSends.get(entries[0]);
    if (first === undefined) {
      return;
    }
    const cache: ChatMessageCache | undefined = this.caches.get(chatId);
    if (cache !== undefined) {
      this.removeById(cache, first.localId);
    }
    this.notifyChanged(chatId);
  }

  // ---------------- 缓存与排序 ----------------

  private createCache(chatId: number): ChatMessageCache {
    this.cacheGenerationSeq += 1;
    const cache: ChatMessageCache = {
      chatId: chatId,
      messages: new Array<Record<string, Object>>(),
      hasMore: true,
      oldestLoadedId: 0,
      initialRequested: false,
      threadId: 0,
      loadingOlder: false,
      lastReadOutboxId: 0,
      lastViewedMaxId: 0,
      stale: false,
      generation: this.cacheGenerationSeq
    };
    // 已读回执初值取 chat 对象存量游标（随后由 updateChatReadOutbox 增量推进；
    // M5 复审 LOW 修复：ChatListStore 已联动同步该存量字段，LRU 淘汰重建后种子不再陈旧）
    const chat: Record<string, Object> | undefined = ChatListStore.getInstance().getChat(chatId);
    if (chat !== undefined) {
      cache.lastReadOutboxId = TdJson.readNumber(chat, TdField.LAST_READ_OUTBOX_MESSAGE_ID);
    }
    this.caches.set(chatId, cache);
    return cache;
  }

  private ensureCache(chatId: number): ChatMessageCache {
    const existing: ChatMessageCache | undefined = this.caches.get(chatId);
    if (existing !== undefined) {
      return existing;
    }
    return this.createCache(chatId);
  }

  /** LRU：激活提队首，超限淘汰队尾缓存（activeChatId 恒在队首不受影响） */
  private touchLru(chatId: number): void {
    const index: number = this.recentChatIds.indexOf(chatId);
    if (index >= 0) {
      this.recentChatIds.splice(index, 1);
    }
    this.recentChatIds.unshift(chatId);
    while (this.recentChatIds.length > CACHED_CHAT_LIMIT) {
      const evicted: number | undefined = this.recentChatIds.pop();
      if (evicted === undefined) {
        break;
      }
      this.caches.delete(evicted);
      hilog.info(LOG_DOMAIN, TAG, 'cache evicted by LRU: chat=%{public}s', `${evicted}`);
    }
  }

  /**
   * 消息入库（去重幂等）：
   * - 已存在同 id → 原位替换（编辑/状态变化天然收敛）；
   * - 负数 id（本地占位/临时消息）→ 追加队尾（逻辑上最新，负数 id 无时序含义）；
   * - 正数 id → 插入首个更大正数 id 之前（server id 升序），且始终位于负数 id 段之前。
   * 返回是否为新增（分页到底判定用）。
   */
  private insertMessage(cache: ChatMessageCache, message: Record<string, Object>): boolean {
    const id: number = TdJson.readNumber(message, TdField.ID);
    if (id === 0) {
      return false;
    }
    if (this.readChatId(message) === 0) {
      message[TdField.CHAT_ID] = cache.chatId; // 防御：占位/异常缺 chat_id
    }
    for (let i: number = 0; i < cache.messages.length; i++) {
      const existingId: number = TdJson.readNumber(cache.messages[i], TdField.ID);
      if (existingId === id) {
        cache.messages[i] = message;
        return false;
      }
      if (id > 0 && (existingId > id || existingId < 0)) {
        cache.messages.splice(i, 0, message);
        return true;
      }
    }
    cache.messages.push(message);
    return true;
  }

  private removeById(cache: ChatMessageCache, id: number): boolean {
    for (let i: number = 0; i < cache.messages.length; i++) {
      if (TdJson.readNumber(cache.messages[i], TdField.ID) === id) {
        cache.messages.splice(i, 1);
        return true;
      }
    }
    return false;
  }

  private findById(cache: ChatMessageCache, id: number): Record<string, Object> | undefined {
    for (let i: number = 0; i < cache.messages.length; i++) {
      if (TdJson.readNumber(cache.messages[i], TdField.ID) === id) {
        return cache.messages[i];
      }
    }
    return undefined;
  }

  /** 刷新上翻游标：首个正数 id（数组头部，若为本地负数段则跳过取后续正数） */
  private refreshOldestLoaded(cache: ChatMessageCache): void {
    for (let i: number = 0; i < cache.messages.length; i++) {
      const id: number = TdJson.readNumber(cache.messages[i], TdField.ID);
      if (id > 0) {
        cache.oldestLoadedId = id;
        return;
      }
    }
  }

  /** messageText 纯文本提取（content.text.text；富文本渲染见 core/RichText，此处仅取纯文本供重发） */
  private extractText(message: Record<string, Object>): string {
    const content: Record<string, Object> | null = TdJson.readRecord(message, TdField.CONTENT);
    if (content === null) {
      return '';
    }
    const typeObj: Object | undefined = content[TdField.TYPE];
    if (typeObj !== TdMessageContent.TEXT) {
      return '';
    }
    const formatted: Record<string, Object> | null = TdJson.readRecord(content, TdField.TEXT);
    if (formatted === null) {
      return '';
    }
    const textObj: Object | undefined = formatted[TdField.TEXT];
    return typeof textObj === 'string' ? textObj : '';
  }

  // ---------------- 工具 ----------------

  private readChatId(source: Record<string, Object>): number {
    return TdJson.readNumber(source, TdField.CHAT_ID);
  }

  /**
   * 查询会话置顶消息（Index md/lg 置顶栏 / ChatPage 顶栏共用）：searchChatMessages
   * filter=searchMessagesFilterPinned，返回最新一条置顶消息（无则 null）。
   * extra 序号化：固定 extra 并发等待会导致 duplicate waiter reject（PR31 审计 P1-2）。
   */
  queryPinnedMessage(chatId: number): Promise<Record<string, Object> | null> {
    this.pinnedQuerySeq += 1;
    const extra: string = `pinnedQuery_${this.pinnedQuerySeq}`;
    const found: Promise<Record<string, Object> | null> = new Promise(
      (resolve: (message: Record<string, Object> | null) => void): void => {
        TdUpdateRouter.getInstance().waitForExtra(extra, 10000)
          .then((update: Record<string, Object>): void => {
            const typeObj: Object | undefined = update[TdField.TYPE];
            if (typeObj !== TdType.FOUND_CHAT_MESSAGES) {
              resolve(null);
              return;
            }
            const messagesObj: Object | undefined = update['messages'];
            if (!Array.isArray(messagesObj) || (messagesObj as Array<Object>).length === 0) {
              resolve(null);
              return;
            }
            resolve(TdJson.asRecord((messagesObj as Array<Object>)[0]));
          })
          .catch((): void => {
            resolve(null);
          });
      });
    const request: Record<string, Object> = {
      ['@type']: TdReq.SEARCH_CHAT_MESSAGES,
      'chat_id': chatId,
      'query': '',
      'from_message_id': 0,
      'offset': 0,
      'limit': 1,
      'filter': { ['@type']: TdType.FILTER_PINNED } as Record<string, Object>
    };
    request[TdField.EXTRA] = extra;
    TdClient.getInstance().send(request);
    return found;
  }

  /** MessageTopic 引用构造（F19）：搜索/发送两处共用，避免字面量漂移 */
  private forumTopicRef(threadId: number): Record<string, Object> {
    return {
      ['@type']: 'messageTopicForum',
      'forum_topic_id': threadId
    };
  }

  /** 话题视图过滤（F19）：缓存处于话题视图且消息属于他话题时返回 true（丢弃该消息） */
  private isForeignTopic(cache: ChatMessageCache, message: Record<string, Object>): boolean {
    return cache.threadId > 0 && this.messageTopicId(message) !== cache.threadId;
  }

  /** 消息所属论坛话题 id（F19）：messageTopicForum → forum_topic_id；非话题消息为 0 */
  private messageTopicId(message: Record<string, Object>): number {
    const topic: Record<string, Object> | null = TdJson.readRecord(message, 'topic_id');
    if (topic === null) {
      return 0;
    }
    const typeObj: Object | undefined = topic[TdField.TYPE];
    if (typeObj !== 'messageTopicForum') {
      return 0;
    }
    return TdJson.readNumber(topic, 'forum_topic_id');
  }

  private notifyChanged(chatId: number): void {
    for (const observer of this.observers) {
      try {
        observer(chatId);
      } catch (err) {
        hilog.error(LOG_DOMAIN, TAG, 'observer error: %{private}s', JSON.stringify(err));
      }
    }
  }
}
