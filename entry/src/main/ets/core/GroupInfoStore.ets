/**
 * 群组/频道信息（F18）：成员数、简介、成员列表、退出。
 *
 * 数据链（TDLib 1.8.63）：
 *   getChat{chat_id}                    → chat.type.{supergroup|basicGroup}.id
 *   getSupergroupFullInfo{supergroup_id} → member_count / description
 *   getSupergroupMembers{supergroup_id, filter: supergroupMembersFilterRecent, offset, limit}
 *   getBasicGroupFullInfo{basic_group_id} → member_count / description / members[]
 *   leaveChat{chat_id}                   → 退出
 *
 * 本环境服务端请求普遍超时：所有请求都带 @extra 等回复，超时即置 error 状态（UI 只显示"加载失败/重试"），
 * 不做乐观假数据。日志红线：群简介/成员名不落日志，只记 chatId 与错误。
 */
import { TdClient } from '../tdlib/TdClient';
import { TdUpdateRouter, TdRouteHandler } from '../core/TdUpdateRouter';
import { TdReq, TdField, TdType, TdUpdate, ErrorType } from './TdConstants';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'GroupInfoStore';
const LOG_DOMAIN: number = 0x0012;
const REQUEST_TIMEOUT_MS: number = 8000;
/** 成员分页大小（官方 getSupergroupMembers 单页上限同量级） */
const MEMBERS_PAGE_SIZE: number = 50;

/** 成员投影（UI 只需这些） */
export class GroupMember {
  userId: number = 0;
  name: string = '';
  /** 是否是创建者/管理员（API 只给 status，UI 显示「群主/管理员」小标） */
  role: string = '';
}

/** 群信息快照 */
export class GroupInfoSnapshot {
  chatId: number = 0;
  title: string = '';
  /** group / channel / basicGroup */
  kind: string = '';
  memberCount: number = 0;
  description: string = '';
  members: Array<GroupMember> = [];
  /** 是否还有更多成员（members.length < memberCount） */
  hasMore: boolean = false;
  /** 正在加载下一页（防重复触发） */
  loadingMore: boolean = false;
  /** 超级群 id（普通群为 0；成员分页用） */
  supergroupId: number = 0;
  /** 群头像（supergroupFullInfo.photo；0 = 无） */
  photoFileId: number = 0;
  photoSmallFileId: number = 0;
  photoMini: string = '';
  /** idle / loading / ready / error */
  state: string = 'idle';
}

export type GroupInfoObserver = (chatId: number) => void;

export class GroupInfoStore {
  private static instance: GroupInfoStore | null = null;
  static getInstance(): GroupInfoStore {
    if (GroupInfoStore.instance === null) {
      GroupInfoStore.instance = new GroupInfoStore();
    }
    return GroupInfoStore.instance;
  }

  private readonly snapshots: Map<number, GroupInfoSnapshot> = new Map();
  private readonly observers: Array<GroupInfoObserver> = [];
  private started: boolean = false;
  private seq: number = 0;

  start(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    const router: TdUpdateRouter = TdUpdateRouter.getInstance();
    router.register(TdUpdate.CHAT_TITLE, this.onChatTitle);
  }

  addObserver(observer: GroupInfoObserver): void {
    if (!this.observers.includes(observer)) {
      this.observers.push(observer);
    }
  }

  removeObserver(observer: GroupInfoObserver): void {
    const index: number = this.observers.indexOf(observer);
    if (index >= 0) {
      this.observers.splice(index, 1);
    }
  }

  get(chatId: number): GroupInfoSnapshot {
    const cached: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
    return cached === undefined ? new GroupInfoSnapshot() : cached;
  }

  /** 标题被改名时同步（成员数等其余字段仍靠下次 load 刷新） */
  private readonly onChatTitle: TdRouteHandler = (update: Record<string, Object>): void => {
    const chatId: number = this.readNumber(update, TdField.CHAT_ID);
    const snapshot: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
    if (snapshot === undefined) {
      return;
    }
    const titleObj: Object | undefined = update[TdField.TITLE];
    if (typeof titleObj === 'string') {
      snapshot.title = titleObj as string;
      this.notify(chatId);
    }
  };

  /**
   * 加载群信息。chatInfo = ChatListStore.getChat(chatId)（必须有，用来拿 supergroup/basicGroup id）。
   * 已 ready 且不强制刷新时直接返回（页面 onAppear 每次都会调）。
   */
  load(chatId: number, chat: Record<string, Object> | undefined, force: boolean = false): void {
    if (chatId === 0 || chat === undefined) {
      return;
    }
    this.start();
    const current: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
    if (!force && current !== undefined && (current.state === 'ready' || current.state === 'loading')) {
      return;
    }
    const snapshot: GroupInfoSnapshot = new GroupInfoSnapshot();
    snapshot.chatId = chatId;
    snapshot.state = 'loading';
    const titleObj: Object | undefined = chat[TdField.TITLE];
    snapshot.title = typeof titleObj === 'string' ? titleObj as string : '';
    this.snapshots.set(chatId, snapshot);
    this.notify(chatId);

    const type: Record<string, Object> | null = this.asRecord(chat['type']);
    if (type === null) {
      snapshot.state = 'error';
      this.notify(chatId);
      return;
    }
    const tagObj: Object | undefined = type[TdField.TYPE];
    const tag: string = typeof tagObj === 'string' ? tagObj as string : '';
    if (tag === TdType.CHAT_TYPE_SUPERGROUP) {
      snapshot.kind = type['is_channel'] === true ? 'channel' : 'group';
      const supergroupId: number = this.readNumber(type, 'supergroup_id');
      snapshot.supergroupId = supergroupId;
      this.requestSupergroup(chatId, supergroupId);
      return;
    }
    if (tag === TdType.CHAT_TYPE_BASIC_GROUP) {
      snapshot.kind = 'basicGroup';
      const basicGroupId: number = this.readNumber(type, 'basic_group_id');
      this.requestBasicGroup(chatId, basicGroupId);
      return;
    }
    // 私聊没群信息
    snapshot.state = 'error';
    this.notify(chatId);
  }

  private requestSupergroup(chatId: number, supergroupId: number): void {
    if (supergroupId === 0) {
      this.fail(chatId);
      return;
    }
    this.seq += 1;
    const extra: string = `sgFull_${this.seq}`;
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_SUPERGROUP_FULL_INFO,
      'supergroup_id': supergroupId
    };
    request[TdField.EXTRA] = extra;
    TdUpdateRouter.getInstance().waitForExtra(extra, REQUEST_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        const snapshot: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
        if (snapshot === undefined) {
          return;
        }
        // @extra 回复也可能是 error（不得当成功处理——否则空数据被当成"0 个成员"）
        if (this.isErrorReply(update)) {
          hilog.warn(LOG_DOMAIN, TAG, 'supergroup full error: chat=%{public}d', chatId);
          this.fail(chatId);
          return;
        }
        snapshot.memberCount = this.readNumber(update, 'member_count');
        const descObj: Object | undefined = update['description'];
        snapshot.description = typeof descObj === 'string' ? descObj as string : '';
        this.fillPhoto(snapshot, update['photo']);
        hilog.info(LOG_DOMAIN, TAG, 'supergroup full: chat=%{public}d members=%{public}d',
          chatId, snapshot.memberCount);
        this.requestSupergroupMembers(chatId, supergroupId, 0);
      })
      .catch((reason: string): void => {
        hilog.warn(LOG_DOMAIN, TAG, 'supergroup full failed: chat=%{public}d %{public}s', chatId, reason);
        this.fail(chatId);
      });
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'getSupergroupFullInfo: supergroup=%{public}d', supergroupId);
  }

  /** 成员分页：offset=0 首屏；>0 追加（页面滚到底触发） */
  loadMoreMembers(chatId: number): void {
    const snapshot: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
    if (snapshot === undefined || snapshot.loadingMore || !snapshot.hasMore) {
      return;
    }
    // supergroupId 由快照携带（避免页面再查 chat）
    if (snapshot.supergroupId === 0) {
      return; // 普通群成员一次性给全，没有分页
    }
    snapshot.loadingMore = true;
    this.notify(chatId);
    this.requestSupergroupMembers(chatId, snapshot.supergroupId, snapshot.members.length, true);
  }

  private requestSupergroupMembers(chatId: number, supergroupId: number,
    offset: number = 0, append: boolean = false): void {
    this.seq += 1;
    const extra: string = `sgMembers_${this.seq}`;
    const filter: Record<string, Object> = { ['@type']: 'supergroupMembersFilterRecent' };
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_SUPERGROUP_MEMBERS,
      'supergroup_id': supergroupId,
      'filter': filter,
      'offset': offset,
      'limit': 50
    };
    request[TdField.EXTRA] = extra;
    TdUpdateRouter.getInstance().waitForExtra(extra, REQUEST_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        const snapshot: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
        if (snapshot === undefined) {
          return;
        }
        if (this.isErrorReply(update)) {
          // 成员拉取失败但群信息已到手：仍算 ready（页面显示成员数 + 加载失败提示）
          hilog.warn(LOG_DOMAIN, TAG, 'members error: chat=%{public}d', chatId);
          snapshot.state = 'ready';
          snapshot.loadingMore = false;
          this.notify(chatId);
          return;
        }
        const page: Array<GroupMember> = this.projectMembers(update['members']);
        if (append) {
          for (const member of page) {
            snapshot.members.push(member);
          }
        } else {
          snapshot.members = page;
        }
        if (snapshot.memberCount <= 0) {
          snapshot.memberCount = snapshot.members.length;
          const totalObj: Object | undefined = update['total_count'];
          if (typeof totalObj === 'number') {
            snapshot.memberCount = totalObj as number;
          }
        }
        snapshot.loadingMore = false;
        snapshot.hasMore = page.length >= MEMBERS_PAGE_SIZE && snapshot.members.length < snapshot.memberCount;
        snapshot.state = 'ready';
        hilog.info(LOG_DOMAIN, TAG, 'members: chat=%{public}d count=%{public}d',
          chatId, snapshot.members.length);
        this.notify(chatId);
      })
      .catch((reason: string): void => {
        // 成员拉不到但群信息已到手：仍算 ready（只显示成员数 + "成员列表加载失败"）
        const snapshot: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
        hilog.warn(LOG_DOMAIN, TAG, 'members failed: chat=%{public}d %{public}s', chatId, reason);
        if (snapshot !== undefined) {
          snapshot.state = 'ready';
          snapshot.loadingMore = false;
          this.notify(chatId);
        }
      });
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'getSupergroupMembers: supergroup=%{public}d offset=%{public}d',
      supergroupId, offset);
  }

  private requestBasicGroup(chatId: number, basicGroupId: number): void {
    if (basicGroupId === 0) {
      this.fail(chatId);
      return;
    }
    this.seq += 1;
    const extra: string = `bgFull_${this.seq}`;
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_BASIC_GROUP_FULL_INFO,
      'basic_group_id': basicGroupId
    };
    request[TdField.EXTRA] = extra;
    TdUpdateRouter.getInstance().waitForExtra(extra, REQUEST_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        const snapshot: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
        if (snapshot === undefined) {
          return;
        }
        if (this.isErrorReply(update)) {
          hilog.warn(LOG_DOMAIN, TAG, 'basic full error: chat=%{public}d', chatId);
          this.fail(chatId);
          return;
        }
        snapshot.memberCount = this.readNumber(update, 'member_count');
        const descObj: Object | undefined = update['description'];
        snapshot.description = typeof descObj === 'string' ? descObj as string : '';
        snapshot.members = this.projectMembers(update['members']);
        if (snapshot.memberCount <= 0) {
          snapshot.memberCount = snapshot.members.length;
        }
        snapshot.state = 'ready';
        hilog.info(LOG_DOMAIN, TAG, 'basic full: chat=%{public}d members=%{public}d',
          chatId, snapshot.members.length);
        this.notify(chatId);
      })
      .catch((reason: string): void => {
        hilog.warn(LOG_DOMAIN, TAG, 'basic full failed: chat=%{public}d %{public}s', chatId, reason);
        this.fail(chatId);
      });
    TdClient.getInstance().send(request);
    hilog.info(LOG_DOMAIN, TAG, 'getBasicGroupFullInfo: basicGroup=%{public}d', basicGroupId);
  }

  /** 退出群/频道（成功后由 TdLib 推 chat 位置/删除，列表自会刷新） */
  leave(chatId: number): void {
    if (chatId === 0) {
      return;
    }
    TdClient.getInstance().send({
      ['@type']: TdReq.LEAVE_CHAT,
      'chat_id': chatId
    });
    hilog.info(LOG_DOMAIN, TAG, 'leaveChat: chat=%{public}d', chatId);
    this.snapshots.delete(chatId);
    this.notify(chatId);
  }

  /** 群头像投影：supergroupFullInfo.photo 是 chatPhoto（small/large 两档 File） */
  private fillPhoto(snapshot: GroupInfoSnapshot, raw: Object | undefined): void {
    const photo: Record<string, Object> | null = this.asRecord(raw);
    if (photo === null) {
      return;
    }
    const small: Record<string, Object> | null = this.asRecord(photo['small']);
    const big: Record<string, Object> | null = this.asRecord(photo['big']);
    if (small !== null) {
      snapshot.photoSmallFileId = this.readNumber(small, 'id');
      snapshot.photoFileId = this.readNumber(small, 'id');
    }
    if (big !== null) {
      snapshot.photoFileId = this.readNumber(big, 'id');
    }
    const mini: Record<string, Object> | null = this.asRecord(photo['minithumbnail']);
    snapshot.photoMini = mini === null ? '' : this.readString(mini, 'data');
  }

  private projectMembers(raw: Object | undefined): Array<GroupMember> {
    const members: Array<GroupMember> = [];
    if (!Array.isArray(raw)) {
      return members;
    }
    const list: Array<Object> = raw as Array<Object>;
    for (const item of list) {
      const record: Record<string, Object> | null = this.asRecord(item);
      if (record === null) {
        continue;
      }
      const member: GroupMember = new GroupMember();
      member.userId = this.readNumber(record, 'user_id');
      member.name = this.memberName(record);
      member.role = this.memberRole(record);
      if (member.userId !== 0) {
        members.push(member);
      }
    }
    return members;
  }

  /** 名称投影：first_name/last_name 直接拼（不依赖 UserStore，避免异步二次刷新） */
  private memberName(member: Record<string, Object>): string {
    const first: string = this.readString(member, 'first_name');
    const last: string = this.readString(member, 'last_name');
    const joined: string = `${first} ${last}`.trim();
    if (joined.length > 0) {
      return joined;
    }
    const username: string = this.readString(member, 'username');
    return username.length > 0 ? `@${username}` : '';
  }

  /** 角色：chatMemberStatusCreator / administrator → 中文小标 */
  private memberRole(member: Record<string, Object>): string {
    const status: Record<string, Object> | null = this.asRecord(member['status']);
    if (status === null) {
      return '';
    }
    const tagObj: Object | undefined = status[TdField.TYPE];
    const tag: string = typeof tagObj === 'string' ? tagObj as string : '';
    if (tag === 'chatMemberStatusCreator') {
      return '群主';
    }
    if (tag === 'chatMemberStatusAdministrator') {
      return '管理员';
    }
    return '';
  }

  private fail(chatId: number): void {
    const snapshot: GroupInfoSnapshot | undefined = this.snapshots.get(chatId);
    if (snapshot !== undefined) {
      snapshot.state = 'error';
    }
    this.notify(chatId);
  }

  private notify(chatId: number): void {
    for (const observer of this.observers) {
      observer(chatId);
    }
  }

  /** @extra 回复是否为 error 对象 */
  private isErrorReply(update: Record<string, Object>): boolean {
    const typeObj: Object | undefined = update[TdField.TYPE];
    return typeof typeObj === 'string' && (typeObj as string) === ErrorType.INVALID;
  }

  private asRecord(value: Object | undefined): Record<string, Object> | null {
    if (value === undefined || value === null || typeof value !== 'object') {
      return null;
    }
    return value as Record<string, Object>;
  }

  private readNumber(source: Record<string, Object>, field: string): number {
    const value: Object | undefined = source[field];
    return typeof value === 'number' ? value as number : 0;
  }

  private readString(source: Record<string, Object>, field: string): string {
    const value: Object | undefined = source[field];
    return typeof value === 'string' ? value as string : '';
  }
}
