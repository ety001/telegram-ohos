/**
 * 论坛话题数据仓库（F19）。单例。
 *
 * 数据流：激活 forum 群时 getForumTopics 拉首屏（1.8.63 schema：
 * getForumTopics(chat_id, query, offset_date, offset_message_id, offset_forum_topic_id, limit)）；
 * 更新流（1.8.63 实测事件）：
 * - updateForumTopicInfo{info}：新建/改名/图标/隐藏 → upsert 行（is_hidden 移除）；
 * - updateForumTopic 不挂：该事件随读状态高频触达，重拉会自激成 1.5s 循环（实测），
 *   未读/置顶实时留待读标记管线切片；进入列表时 activate 全量拉取校正；
 * - updateNewMessage：本群新消息 → 防抖重拉（last_message 预览/时间/未读数刷新）。
 * 删除话题无专门事件，靠任一次重拉校正。
 *
 * forumTopic.icon.color 为 0x6FB9F0/0xFFD67E/0xCB86DB/0x8EEE98/0xFF93B2/0xFB6F5F 之一，
 * 渲染前拼 0xFF 透明度。日志红线：话题名属会话上下文，仅打 id 与数量。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TdClient } from '../tdlib/TdClient';
import { TdUpdateRouter, TdRouteHandler } from './TdUpdateRouter';
import { TdField, ErrorType, TdUpdate } from './TdConstants';
import { ChatListObserver } from './ChatListStore';
import { MessageContent } from '../core/MessageContent';
import { TimeFormat } from './TimeFormat';

const TAG: string = 'TopicListStore';
const LOG_DOMAIN: number = 0x0012;
const TOPICS_TIMEOUT_MS: number = 30000;

/** 话题行投影（仅 UI 需要的字段） */
export class TopicRow {
  topicId: number = 0;
  name: string = '';
  iconColor: number = 0;
  isGeneral: boolean = false;
  unreadCount: number = 0;
  /** last_message 预览（与会话列表同一提取器） */
  preview: string = '';
  /** last_message 列表时间 */
  timeText: string = '';
}

export class TopicListStore {
  private static instance: TopicListStore | null = null;
  static getInstance(): TopicListStore {
    if (TopicListStore.instance === null) {
      TopicListStore.instance = new TopicListStore();
    }
    return TopicListStore.instance;
  }

  private chatId: number = 0;
  private topics: Array<TopicRow> = [];
  private seq: number = 0;
  private observers: Array<ChatListObserver> = [];
  /** 更新流防抖重拉在途标记（-1 = 无在途） */
  private refreshTimer: number = -1;

  private readonly onTopicsResult: TdRouteHandler = (update: Record<string, Object>): void => {
    this.handleTopics(update);
  };

  private readonly onTopicInfo: TdRouteHandler = (update: Record<string, Object>): void => {
    this.handleTopicInfo(update);
  };

  private readonly onNewMessage: TdRouteHandler = (update: Record<string, Object>): void => {
    this.handleNewMessage(update);
  };

  private readonly onSendSucceeded: TdRouteHandler = (update: Record<string, Object>): void => {
    const msgObj: Object | undefined = update[TdField.MESSAGE];
    if (typeof msgObj !== 'object' || msgObj === null) {
      return;
    }
    const msg: Record<string, Object> = msgObj as Record<string, Object>;
    const chatObj: Object | undefined = msg[TdField.CHAT_ID];
    if (typeof chatObj !== 'number' || (chatObj as number) !== this.chatId) {
      return;
    }
    this.scheduleRefresh();
  };

  start(): void {
    TdUpdateRouter.getInstance().register('forumTopics', this.onTopicsResult);
    TdUpdateRouter.getInstance().register('updateForumTopicInfo', this.onTopicInfo);
    TdUpdateRouter.getInstance().register(TdUpdate.NEW_MESSAGE, this.onNewMessage);
    TdUpdateRouter.getInstance().register(TdUpdate.MESSAGE_SEND_SUCCEEDED, this.onSendSucceeded);
  }

  addObserver(observer: ChatListObserver): void {
    if (!this.observers.includes(observer)) {
      this.observers.push(observer);
    }
  }

  removeObserver(observer: ChatListObserver): void {
    const i: number = this.observers.indexOf(observer);
    if (i >= 0) {
      this.observers.splice(i, 1);
    }
  }

  private notifyChanged(): void {
    for (const o of this.observers) {
      o();
    }
  }

  getChatId(): number {
    return this.chatId;
  }

  getTopics(): Array<TopicRow> {
    return this.topics;
  }

  /** 进入话题列表：切群必拉，同群重进重拉（更新流之外仍以进入时全量拉取为准） */
  activate(chatId: number): void {
    if (chatId === 0) {
      return;
    }
    this.chatId = chatId;
    this.requestTopics(chatId, 0, 0, 0);
  }

  /** 更新流防抖重拉（面板未挂观察者时不拉；同一窗口期只排一次） */
  private scheduleRefresh(): void {
    if (this.chatId === 0 || this.observers.length === 0 || this.refreshTimer >= 0) {
      return;
    }
    this.refreshTimer = setTimeout((): void => {
      this.refreshTimer = -1;
      if (this.chatId !== 0) {
        this.requestTopics(this.chatId, 0, 0, 0);
      }
    }, 1500);
  }

  /** updateForumTopicInfo：新建/改名/图标/隐藏 → 本群话题行 upsert */
  private handleTopicInfo(update: Record<string, Object>): void {
    const infoObj: Object | undefined = update['info'];
    if (typeof infoObj !== 'object' || infoObj === null) {
      return;
    }
    const info: Record<string, Object> = infoObj as Record<string, Object>;
    const chatObj: Object | undefined = info['chat_id'];
    if (typeof chatObj !== 'number' || (chatObj as number) !== this.chatId) {
      return;
    }
    const tidObj: Object | undefined = info['forum_topic_id'];
    const topicId: number = typeof tidObj === 'number' ? tidObj as number : 0;
    if (topicId === 0) {
      return;
    }
    const hidden: boolean = info['is_hidden'] === true;
    let existing: TopicRow | undefined = undefined;
    for (const t of this.topics) {
      if (t.topicId === topicId) {
        existing = t;
        break;
      }
    }
    if (hidden) {
      if (existing !== undefined) {
        this.topics = this.topics.filter((t: TopicRow): boolean => t.topicId !== topicId);
        hilog.info(LOG_DOMAIN, TAG, 'topic hidden: id=%{public}d', topicId);
        this.notifyChanged();
      }
      return;
    }
    if (existing === undefined) {
      // 新建话题：插到 General 之后（General 恒在首位）
      const row: TopicRow = new TopicRow();
      row.topicId = topicId;
      this.applyInfo(row, info);
      const next: Array<TopicRow> = [];
      let inserted: boolean = false;
      for (const t of this.topics) {
        next.push(t);
        if (!inserted && t.isGeneral) {
          next.push(row);
          inserted = true;
        }
      }
      if (!inserted) {
        next.unshift(row);
      }
      this.topics = next;
      hilog.info(LOG_DOMAIN, TAG, 'topic added: id=%{public}d total=%{public}d', topicId, next.length);
    } else {
      this.applyInfo(existing, info);
      hilog.info(LOG_DOMAIN, TAG, 'topic info: id=%{public}d', topicId);
    }
    this.notifyChanged();
  }

  /** forumTopicInfo → 行字段（name/icon/is_general） */
  private applyInfo(row: TopicRow, info: Record<string, Object>): void {
    const nameObj: Object | undefined = info['name'];
    row.name = typeof nameObj === 'string' ? nameObj as string : '';
    const genObj: Object | undefined = info['is_general'];
    row.isGeneral = typeof genObj === 'boolean' ? genObj as boolean : false;
    const iconObj: Object | undefined = info['icon'];
    if (typeof iconObj === 'object' && iconObj !== null) {
      const icon: Record<string, Object> = iconObj as Record<string, Object>;
      const cObj: Object | undefined = icon['color'];
      const c: number = typeof cObj === 'number' ? cObj as number : 0;
      row.iconColor = c === 0 ? 0xFF6FB9F0 : (c | 0xFF000000);
    }
  }

  /**
   * updateNewMessage：本群新消息 → 防抖重拉（last_message 预览/时间/未读）。
   * 发送中的临时消息（sending_state 非空）先跳过——此时服务端还没落库，
   * 立即重拉会拿到旧 last_message（实测差一条）；确认后由 updateMessageSendSucceeded 补拉。
   */
  private handleNewMessage(update: Record<string, Object>): void {
    const msgObj: Object | undefined = update[TdField.MESSAGE];
    if (typeof msgObj !== 'object' || msgObj === null) {
      return;
    }
    const msg: Record<string, Object> = msgObj as Record<string, Object>;
    const chatObj: Object | undefined = msg[TdField.CHAT_ID];
    if (typeof chatObj !== 'number' || (chatObj as number) !== this.chatId) {
      return;
    }
    const stateObj: Object | undefined = msg['sending_state'];
    if (typeof stateObj === 'object' && stateObj !== null) {
      return;
    }
    this.scheduleRefresh();
  }

  private requestTopics(chatId: number, offsetDate: number, offsetMsgId: number, offsetTopicId: number): void {
    this.seq += 1;
    const extra: string = `forumTopics_${this.seq}`;
    const request: Record<string, Object> = {
      ['@type']: 'getForumTopics',
      'chat_id': chatId,
      'query': '',
      'offset_date': offsetDate,
      'offset_message_id': offsetMsgId,
      'offset_forum_topic_id': offsetTopicId,
      'limit': 50
    };
    request['@extra'] = extra;
    TdClient.getInstance().send(request);
    TdUpdateRouter.getInstance().waitForExtra(extra, TOPICS_TIMEOUT_MS)
      .then((resp: Record<string, Object>): void => {
        if (this.chatId === chatId) {
          this.handleTopics(resp);
        }
      })
      .catch((): void => {
        hilog.warn(LOG_DOMAIN, TAG, 'getForumTopics timeout chat=%{public}s', `${chatId}`);
      });
  }

  private handleTopics(update: Record<string, Object>): void {
    const typeObj: Object | undefined = update[TdField.TYPE];
    const type: string = typeof typeObj === 'string' ? typeObj as string : '';
    if (type === ErrorType.INVALID) {
      hilog.warn(LOG_DOMAIN, TAG, 'getForumTopics error chat=%{public}s', `${this.chatId}`);
      return;
    }
    const listObj: Object | undefined = update['topics'];
    if (!Array.isArray(listObj)) {
      return;
    }
    const rows: Array<TopicRow> = [];
    const arr: Array<Record<string, Object>> = listObj as Array<Record<string, Object>>;
    for (const tp of arr) {
      const infoObj: Object | undefined = tp['info'];
      if (typeof infoObj !== 'object' || infoObj === null) {
        continue;
      }
      const info: Record<string, Object> = infoObj as Record<string, Object>;
      const row: TopicRow = new TopicRow();
      const tidObj: Object | undefined = info['forum_topic_id'];
      row.topicId = typeof tidObj === 'number' ? tidObj as number : 0;
      const nameObj: Object | undefined = info['name'];
      row.name = typeof nameObj === 'string' ? nameObj as string : '';
      const genObj: Object | undefined = info['is_general'];
      row.isGeneral = typeof genObj === 'boolean' ? genObj as boolean : false;
      const iconObj: Object | undefined = info['icon'];
      if (typeof iconObj === 'object' && iconObj !== null) {
        const icon: Record<string, Object> = iconObj as Record<string, Object>;
        const cObj: Object | undefined = icon['color'];
        const c: number = typeof cObj === 'number' ? cObj as number : 0;
        row.iconColor = c === 0 ? 0xFF6FB9F0 : (c | 0xFF000000);
      }
      const unreadObj: Object | undefined = tp['unread_count'];
      row.unreadCount = typeof unreadObj === 'number' ? unreadObj as number : 0;
      const lastMsgObj: Object | undefined = tp['last_message'];
      if (typeof lastMsgObj === 'object' && lastMsgObj !== null && !Array.isArray(lastMsgObj)) {
        const lastMsg: Record<string, Object> = lastMsgObj as Record<string, Object>;
        row.preview = MessageContent.previewTextOf(lastMsg);
        const dateObj: Object | undefined = lastMsg['date'];
        if (typeof dateObj === 'number') {
          row.timeText = TimeFormat.formatChatListTime(dateObj, Date.now());
        }
      }
      rows.push(row);
    }
    this.topics = rows;
    hilog.info(LOG_DOMAIN, TAG, 'topics: chat=%{public}s got=%{public}d', `${this.chatId}`, rows.length);
    this.notifyChanged();
  }
}
