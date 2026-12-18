/**
 * 论坛话题数据仓库（F19）。单例。
 *
 * 数据流：激活 forum 群时 getForumTopics 拉首屏（1.8.63 schema：
 * getForumTopics(chat_id, query, offset_date, offset_message_id, offset_forum_topic_id, limit)）；
 * 增量更新流（updateForumTopicInfo/updateForumTopic）路由挂接属后续切片——首版进入页面时全量重拉。
 *
 * forumTopic.icon.color 为 0x6FB9F0/0xFFD67E/0xCB86DB/0x8EEE98/0xFF93B2/0xFB6F5F 之一，
 * 渲染前拼 0xFF 透明度。日志红线：话题名属会话上下文，仅打 id 与数量。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TdClient } from '../tdlib/TdClient';
import { TdUpdateRouter, TdRouteHandler } from './TdUpdateRouter';
import { TdField, ErrorType } from './TdConstants';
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

  private readonly onTopicsResult: TdRouteHandler = (update: Record<string, Object>): void => {
    this.handleTopics(update);
  };

  start(): void {
    TdUpdateRouter.getInstance().register('forumTopics', this.onTopicsResult);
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

  /** 进入话题列表：切群必拉，同群重进重拉（首版无更新流，重进即刷新） */
  activate(chatId: number): void {
    if (chatId === 0) {
      return;
    }
    this.chatId = chatId;
    this.requestTopics(chatId, 0, 0, 0);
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
