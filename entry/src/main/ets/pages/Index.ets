/**
 * 主页（M2）：三栏响应式 + 会话列表 + 认证路由观察者。
 *
 * 响应式（断点见 core/BreakpointTool，PLAN §4）：
 * - lg ≥840vp：导航条 + 会话列表 + 聊天区 三栏（桌面全量形态）
 * - md 600~840vp：会话列表 + 聊天区 两栏（导航条收纳）
 * - sm <600vp：会话列表单栏全宽（导航条收纳为顶部标题栏，聊天区隐藏，点击会话推入 ChatPage）
 *
 * 登录流程的状态驱动跳转唯一入口在本页（Index 常驻栈底不销毁，观察者持续有效）。
 * 登录页只负责提交动作；authState 变化 → 本页路由到对应流程页。
 *
 * 安全区策略：应用未开 setWindowLayoutFullScreen 全屏布局，系统默认避让状态栏/手势条，
 * 页根组件不主动延伸安全区——真机（手机挖孔/手势条）验证挂 M2 验收。
 */
import { router, promptAction } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { TdClient } from '../tdlib/TdClient';
import { AuthService, AppAuthState, AuthStateObserver } from '../core/AuthService';
import { AuthStateType, TdReq, TdUpdate, TdField } from '../core/TdConstants';
import { ChatListStore, ChatListObserver, ChatFolder } from '../core/ChatListStore';
import { MessageStore } from '../core/MessageStore';
import { FileDownloadStore } from '../core/FileDownloadStore';
import { NotificationService, ChatRouteObserver } from '../core/NotificationService';
import { DraftStore } from '../core/DraftStore';
import { UserStore } from '../core/UserStore';
import { StickerStore } from '../core/StickerStore';
import { MessageContent } from '../core/MessageContent';
import { BreakpointTool, Breakpoint, BreakpointObserver } from '../core/BreakpointTool';
import { ChatRowMenuHandlers, chatRowMenuBuilder } from '../components/ChatRowMenu';
import { BackIcon } from '../components/Icons';
import { ChatTopMenuHandlers, chatTopMenuBuilder, MuteDurationDialog, buildChatTopMenuHandlers } from '../components/ChatTopMenu';
import { openChatProfile, showClearHistoryConfirm, showDeleteChatConfirm, showLeaveConfirm } from '../components/ChatMenuConfirm';
import { ChatUi, ChatRowModel, ChatMetrics } from './ChatUi';
import { ChatListDataSource } from './ChatListDataSource';
import { ChatPanel } from '../components/ChatPanel';
import { ForumTopicsPanel } from '../components/ForumTopicsPanel';
import { TopicListStore, TopicRow } from '../core/TopicListStore';
import { ChatAvatar } from '../components/ChatAvatar';
import { SymbolIcon, MoreIcon } from '../components/Icons';

/** 认证状态 → 中文提示（M2 复审建议：技术串不直出用户 UI） */
class AuthStateTextMap {
  static toText(state: string): string {
    switch (state) {
      case AppAuthState.INITIAL:
      case AppAuthState.TD_INITIALIZING:
        return '初始化中…';
      case AppAuthState.CREDENTIALS_MISSING:
        return '待配置 API 凭证';
      case AppAuthState.CREDENTIALS_ERROR:
        return '凭证校验失败';
      case AppAuthState.WAIT_TDLIB_PARAMETERS:
        return '待配置参数';
      case AppAuthState.WAIT_PHONE_NUMBER:
        return '待输入手机号';
      case AuthStateType.WAIT_CODE:
        return '待输入验证码';
      case AuthStateType.WAIT_PASSWORD:
        return '待输入两步验证密码';
      case AuthStateType.WAIT_REGISTRATION:
        return '待注册';
      case AuthStateType.WAIT_EMAIL_ADDRESS:
        return '待输入邮箱';
      case AuthStateType.WAIT_EMAIL_CODE:
        return '待输入邮箱验证码';
      case AuthStateType.WAIT_OTHER_DEVICE:
        return '待其他设备确认';
      case AppAuthState.READY:
        return '已就绪';
      case AuthStateType.LOGGING_OUT:
        return '登出中…';
      default:
        return state;
    }
  }
}

// M1 连通验证：TDLib 版本探测（td_execute getOption(version)）
const TD_STATUS_ERROR: string = 'TDLib 未连通（td_execute 不可用）';

// 布局尺寸（单位：vp）；会话列表几何/字号/行态走 ChatMetrics 令牌（对齐官方桌面端）

const PAGE_CREDENTIALS: string = 'pages/CredentialsPage';
const PAGE_LOGIN: string = 'pages/LoginPage';
const PAGE_VERIFY: string = 'pages/VerifyCodePage';
const PAGE_PASSWORD: string = 'pages/PasswordPage';
const PAGE_QR_LOGIN: string = 'pages/QrLoginPage';
const PAGE_CHAT: string = 'pages/ChatPage';
const PAGE_FORUM: string = 'pages/ForumPage';

/**
 * 首页：响应式三栏 + 会话列表 + TDLib 连通状态 + 认证路由。
 */
@Entry
@Component
struct Index {
  /** F20：主题代次（ThemeStore.setMode 自增）；build 里按奇偶切换分支强制整页重挂载 */
  @StorageLink('uiThemeRev') themeRev: number = 0;

  @State tdStatusText: string = 'TDLib 检测中…';
  @State tdConnected: boolean = false;
  @State authStateText: string = '';
  @State loggedIn: boolean = false;
  @State breakpoint: string = Breakpoint.SM;
   @State searchText: string = '';
  /** 服务端搜索防抖句柄（M6-4） */
  private serverSearchTimer: number = -1;
  /** 聊天区搜索条开关（M6-5，@Link 传入 ChatPanel） */
  @State chatSearchOpen: boolean = false;
  /** 输入面板开关（M7-A1，@Link 传入 ChatPanel） */
  @State chatPanelKind: string = '';
  /** 聊天区顶栏状态行（UI 打磨：私聊 在线/最后见于…） */
  @State chatStatusLine: string = '';
  /** 置顶消息（M7-D2，md/lg 聊天区） */
  @State chatPinnedId: number = 0;
  @State chatPinnedPreview: string = '';
  @State chatJumpRequest: number = 0;
  private readonly chatUserObserver: () => void = (): void => {
    this.refreshChatStatus();
  };
  @State visibleCount: number = 0;
  @State selectedChatId: number = 0;
  @State selectedChatTitle: string = '';
  /** F19：选中会话是否为 forum 群（md/lg 右栏内嵌话题列表，左栏列表不隐藏） */
  @State selectedChatIsForum: boolean = false;
  /** F19：forum 话题视图当前话题 id（0 = 话题列表本身） */
  @State selectedThreadId: number = 0;
  // 行胶囊高亮态（md/lg）：悬停 / 按压（tweb hover/active 填充灰）
  @State hoveredChatId: number = 0;
  @State pressedChatId: number = 0;
  // F15 归档面板：打开态 + 行模型（每次打开/仓库变化重建）
  @State archivedOpen: boolean = false;
  @State archivedRows: Array<ChatRowModel> = [];
  /** 归档会话数（@State：if 条件要用它触发重建，不能直接调仓库 getter） */
  @State archivedCount: number = 0;
  /** 归档会话未读总数（入口行角标） */
  @State archivedUnread: number = 0;
  /** 文件夹未读角标刷新信号（listObserver 自增；folderTab 读取建立依赖） */
  @State unreadRev: number = 0;
  /** F15 会话文件夹 tab（空 = 不显示 tab 栏） */
  @State folders: Array<ChatFolder> = [];
  /** 当前文件夹（0 = 全部） */
  @State activeFolderId: number = 0;

  // LazyForEach 数据源（非 @State：内部经 onDataReloaded 自通知）
  private dataSource: ChatListDataSource = new ChatListDataSource();
  private lastRoutedState: string = '';
  // 观察者提为成员属性：aboutToDisappear 注销，防泄漏（M2 复审 MEDIUM 修复沿用）
  private readonly authObserver: AuthStateObserver = (appState: string, raw: Record<string, Object>): void => {
    this.authStateText = AuthStateTextMap.toText(appState);
    this.loggedIn = appState === AppAuthState.READY;
    this.syncChatStoreLifecycle(appState);
    this.handleAuthRoute(appState);
    // 通知点击路由：消费时机收敛到登录就绪（READY）——未登录态不消费、pending 保留到登录完成，
    // 防冷启动点击被认证中间态静默吞掉（复审 HIGH-1）；防重靠 pending 取出即清，天然幂等
    if (appState === AppAuthState.READY) {
      this.applyPendingNotificationChat();
    }
  };
  private readonly breakpointObserver: BreakpointObserver = (breakpoint: string): void => {
    this.breakpoint = breakpoint;
  };
  private readonly listObserver: ChatListObserver = (): void => {
    this.refreshVisibleCount();
    this.archivedCount = ChatListStore.getInstance().archivedCount();
    this.archivedUnread = ChatListStore.getInstance().archivedUnreadTotal();
    this.unreadRev += 1;
    this.syncFolders();
    if (this.archivedOpen) {
      this.reloadArchived();
    }
  };
  // 通知点击路由（应用存活时 EntryAbility.onNewWant → 观察者直达）
  private readonly notificationChatObserver: ChatRouteObserver = (chatId: number): void => {
    this.openNotificationChat(chatId);
  };

  aboutToAppear(): void {
    this.probeTdlib();
    AuthService.getInstance().start();
    AuthService.getInstance().onAuthState(this.authObserver);
    BreakpointTool.getInstance().addObserver(this.breakpointObserver);
    ChatListStore.getInstance().addObserver(this.listObserver);
    UserStore.getInstance().addObserver(this.chatUserObserver);
    NotificationService.getInstance().addChatRouteObserver(this.notificationChatObserver);
    this.refreshVisibleCount();
    this.archivedCount = ChatListStore.getInstance().archivedCount();
    this.archivedUnread = ChatListStore.getInstance().archivedUnreadTotal();
    // 冷启动点击通知：EntryAbility.onCreate 已暂存 chatId；此时通常未登录（applyPending 内
    // 守卫不消费），待 authState 流转到 READY 由 authObserver 消费路由（复审 HIGH-1）
    this.applyPendingNotificationChat();
  }

  aboutToDisappear(): void {
    AuthService.getInstance().offAuthState(this.authObserver);
    UserStore.getInstance().removeObserver(this.chatUserObserver);
    BreakpointTool.getInstance().removeObserver(this.breakpointObserver);
    ChatListStore.getInstance().removeObserver(this.listObserver);
    NotificationService.getInstance().removeChatRouteObserver(this.notificationChatObserver);
    this.dataSource.dispose();
    // PR16 审计 P2：销毁清防抖 timer（悬挂回调不再触发）
    if (this.serverSearchTimer >= 0) {
      clearTimeout(this.serverSearchTimer);
      this.serverSearchTimer = -1;
    }
  }

  /** 会话仓库生命周期：ready 拉首屏；离开 ready（登出/重登）重置，authState 流转自动回登录页 */
  /** 上次见到的登录态（F22：草稿清理只在真正离开 READY 时发生，启动期状态流转不清） */
  private lastAuthState: string = '';

  private syncChatStoreLifecycle(appState: string): void {
    // 草稿只在「真的从登录态离开」时清（登出/换号）；启动早期的状态流转（init→waitXxx）
    // 不是登出——若也清，会把刚 init 加载的落盘草稿立刻抹成 '{}'（F22 实测踩过）
    const leavingReady: boolean = this.lastAuthState === AppAuthState.READY && appState !== AppAuthState.READY;
    this.lastAuthState = appState;
    if (appState === AppAuthState.READY) {
      ChatListStore.getInstance().start();
      MessageStore.getInstance().start();
      FileDownloadStore.getInstance().start();
      NotificationService.getInstance().start();
    } else {
      ChatListStore.getInstance().reset();
      MessageStore.getInstance().reset();
      FileDownloadStore.getInstance().reset();
      NotificationService.getInstance().reset();
      if (leavingReady) {
        DraftStore.getInstance().reset();
      }
      StickerStore.getInstance().reset();
      this.selectedChatId = 0;
      this.selectedChatTitle = '';
      this.selectedChatIsForum = false;
      this.selectedThreadId = 0;
      this.chatStatusLine = '';
      this.chatPanelKind = '';
      this.chatSearchOpen = false;
    }
  }

  /** 聊天区顶栏状态行（私聊 在线/最后见于…） */
  private refreshChatStatus(): void {
    const userId: number = ChatListStore.getInstance().privateUserIdOf(this.selectedChatId);
    if (userId === 0) {
      this.chatStatusLine = '';
      return;
    }
    const text: string | null = UserStore.getInstance().statusText(userId);
    this.chatStatusLine = text === null ? '' : text;
  }

  /** 置顶条刷新（M7-D2，md/lg）：searchChatMessages(filterPinned) 主动查询 */
  private refreshChatPinned(): void {
    if (this.selectedChatId === 0) {
      this.chatPinnedId = 0;
      this.chatPinnedPreview = '';
      return;
    }
    this.queryChatPinned().then((found: Record<string, Object> | null): void => {
      if (found === null) {
        this.chatPinnedId = 0;
        this.chatPinnedPreview = '';
        return;
      }
      const idObj: Object | undefined = found[TdField.ID];
      this.chatPinnedId = typeof idObj === 'number' ? idObj : 0;
      this.chatPinnedPreview = MessageContent.previewTextOf(found);
    });
  }

  private queryChatPinned(): Promise<Record<string, Object> | null> {
    return MessageStore.getInstance().queryPinnedMessage(this.selectedChatId);
  }

  private refreshVisibleCount(): void {
    this.visibleCount = this.dataSource.totalCount();
    if (this.selectedChatId !== 0) {
      // 会话操作菜单可删除当前选中会话：列表更新时校验选中项仍存在（md/lg 右侧聊天区回空态）
      // F15：归档会话不在主列表，但仍可选中（归档面板点开）
      if (!ChatListStore.getInstance().getOrderedIds().includes(this.selectedChatId) &&
        !ChatListStore.getInstance().getArchivedIds().includes(this.selectedChatId)) {
        this.selectedChatId = 0;
        this.selectedChatTitle = '';
        this.selectedChatIsForum = false;
        this.selectedThreadId = 0;
        this.chatStatusLine = '';
        return;
      }
      const title: string = ChatListStore.getInstance().getTitle(this.selectedChatId);
      if (title.length > 0) {
        this.selectedChatTitle = title;
      }
    }
  }

  /**
   * 服务端搜索防抖（M6-4）：300ms 静默后 searchChats；结果与当前 query 一致才合入
   * （竞态防护在 DataSource.setServerResult）。搜索命中未加载会话经 getChat 补拉后
   * storeObserver 触发刷新。
   */
  private scheduleServerSearch(value: string): void {
    if (this.serverSearchTimer >= 0) {
      clearTimeout(this.serverSearchTimer);
    }
    const query: string = value;
    this.serverSearchTimer = setTimeout((): void => {
      this.serverSearchTimer = -1;
      const keyword: string = query.trim();
      if (keyword.length === 0) {
        return;
      }
      ChatListStore.getInstance().searchChatsServer(keyword)
        .then((ids: Array<number>): void => {
          this.dataSource.setServerResult(keyword, ids);
          this.refreshVisibleCount();
        });
    }, 300);
  }

  // M1 验收载体：td_execute getOption(version)（登录前配置类请求，纯内存瞬时返回）。
  // 1.8.63 td_api.tl:14694：getOption 仅 "version"/"commit_hash" 可同步调用；
  // 原 getVersion 系后版 API（1.8.63 不存在），td_execute 返回 error 400 Function not found。
  private probeTdlib(): void {
    try {
      const request: Record<string, Object> = { '@type': TdReq.GET_OPTION, 'name': 'version' };
      const response: Record<string, Object> = TdClient.getInstance().execute(request);
      const typeObj: Object | undefined = response[TdField.TYPE];
      const type: string = typeof typeObj === 'string' ? typeObj as string : '';
      if (type === TdUpdate.OPTION_VALUE_STRING) {
        const rawVersion: Object | undefined = response[TdField.VALUE];
        if (typeof rawVersion === 'string') {
          this.tdStatusText = `TDLib ${rawVersion} · connected`;
          this.tdConnected = true;
          return;
        }
      }
      // 非 optionValueString（如 error）：透传 @type 与 message 便于定位
      const msgObj: Object | undefined = response[TdField.MESSAGE];
      const detail: string = typeof msgObj === 'string' ? msgObj as string : type;
      this.tdStatusText = `${TD_STATUS_ERROR}: ${detail}`;
      this.tdConnected = false;
    } catch (error) {
      // 诊断增强：透传真实错误（BusinessError.code / Error.message），定位 td_execute 不可用根因
      const err = error as BusinessError;
      this.tdStatusText = `${TD_STATUS_ERROR}: ${err.message ?? ''} (code=${err.code ?? '?'})`;
      this.tdConnected = false;
    }
  }

  /** 认证状态驱动路由（防重：同状态只路由一次；流程页通过 pushUrl 压栈保留 back 语义） */
  private handleAuthRoute(appState: string): void {
    if (appState === this.lastRoutedState) {
      return;
    }
    this.lastRoutedState = appState;
    switch (appState) {
      case AppAuthState.CREDENTIALS_MISSING:
        this.routeToPage(PAGE_CREDENTIALS);
        break;
      case AppAuthState.CREDENTIALS_ERROR:
        // 冷启动存量凭证失效：引导回凭证页修改（M2 复审 L4 修复）
        this.routeToPage(PAGE_CREDENTIALS);
        break;
      case AppAuthState.WAIT_PHONE_NUMBER:
        this.routeToPage(PAGE_LOGIN);
        break;
      case AuthStateType.WAIT_CODE:
        this.routeToPage(PAGE_VERIFY);
        break;
      case AuthStateType.WAIT_PASSWORD:
        this.routeToPage(PAGE_PASSWORD);
        break;
      case AuthStateType.WAIT_OTHER_DEVICE:
        // F17：QR 登录页（同态防重保证 link 轮换不重复路由；页面自订观察者吃新 link 重绘）
        this.routeToPage(PAGE_QR_LOGIN);
        break;
      case AuthStateType.LOGGING_OUT:
      case AuthStateType.CLOSED:
        // F38：登出/客户端重建——回登录页（登出确认后 UI 无流转的缺陷修复）
        this.routeToPage(PAGE_LOGIN);
        break;
      case AppAuthState.READY:
        // 登录完成：清登录流程栈，回到本页（重建实例重新探测，无害）
        if (Number.parseInt(router.getLength()) > 1) {
          router.clear();
          router.replaceUrl({ url: 'pages/Index' });
        }
        break;
      default:
        break;
    }
  }

  private routeToPage(url: string): void {
    // F39 P1：栈顶已在该页则跳过——LOGGING_OUT/CLOSED 与 waitPhoneNumber 相继路由
    // PAGE_LOGIN 时避免双 push（返回栈出现两个 LoginPage）
    const state: router.RouterState | undefined = router.getState();
    if (state !== undefined && state.path === url) {
      return;
    }
    router.pushUrl({ url: url }).catch((err: Error): void => {
      console.error(`route to ${url} failed: ${err.message}`);
    });
  }

  /** 设置菜单（M6-8 收敛）：设置单入口 → SettingsPage（通知预览/代理/登出/关于） */
  private settingsMenu(): Array<MenuElement> {
    const items: Array<MenuElement> = [
      {
        value: '设置',
        action: (): void => {
          this.routeToPage('pages/SettingsPage');
        }
      }
    ];
    return items;
  }

  private openChat(row: ChatRowModel): void {
    if (row.chatId === 0) {
      return;
    }
    if (ChatListStore.getInstance().isForumChat(row.chatId)) {
      if (this.breakpoint === Breakpoint.SM) {
        // sm：单栏栈页（ForumPage）
        const params: Record<string, Object> = { 'chatId': row.chatId };
        router.pushUrl({ url: PAGE_FORUM, params: params }).catch((err: Error): void => {
          console.error(`route to forum failed: ${err.message}`);
        });
        return;
      }
      // md/lg：右栏内嵌话题列表（tdesktop：Data::ForumTopic 就是 Dialogs::Entry，
      // 打开 forum = 主区显示话题列表，左栏会话列表常驻不隐藏）
      this.selectedChatId = row.chatId;
      this.selectedChatTitle = ChatListStore.getInstance().getTitle(row.chatId);
      this.selectedChatIsForum = true;
      this.selectedThreadId = 0;
      this.refreshChatStatus();
      this.refreshChatPinned();
      return;
    }
    this.selectedChatIsForum = false;
    this.selectedThreadId = 0;
    if (this.breakpoint === Breakpoint.SM) {
      const params: Record<string, Object> = { 'chatId': row.chatId };
      router.pushUrl({ url: PAGE_CHAT, params: params }).catch((err: Error): void => {
        console.error(`route to chat failed: ${err.message}`);
      });
      return;
    }
    // md/lg：右侧聊天区内嵌 ChatPanel（消息流 + 输入区，与 sm ChatPage 复用同一组件）
    this.selectedChatId = row.chatId;
    this.selectedChatTitle = ChatListStore.getInstance().getTitle(row.chatId);
    this.refreshChatStatus();
    this.refreshChatPinned();
  }

  /**
   * 通知点击路由目标会话（wantAgent → EntryAbility onCreate/onNewWant → 本方法）：
   * 登录态才路由（未登录静默返回，暂存 pending 由 authState READY 时再消费，见 applyPendingNotificationChat）；
   * sm 推 ChatPage（推前先栈归一化：栈内至多一个 ChatPage 且 Index 页常驻栈底），
   * md/lg 选中右侧聊天区（子页面在栈上时先退回本页）。
   */
  private openNotificationChat(chatId: number): void {
    if (chatId === 0 || !this.loggedIn) {
      return;
    }
    // 本方法即直达消费点：路由成立即清掉 handleLaunchWant 暂存的 pending。必须在下方
    // 栈归一化之前清——replaceUrl 重建 Index 时 onAuthState「订阅即回放」当前 ready 态，
    // 新实例会再消费一次 pending；不清则重复 push ChatPage，破坏「至多一个 ChatPage」不变式。
    NotificationService.getInstance().consumePendingChatId();
    if (this.breakpoint === Breakpoint.SM) {
      // 栈归一化（复审 MEDIUM-3）：栈上已有 ChatPage/子页面时无条件 push 会堆出
      // [Index, ChatPage(B), ChatPage(A)]——底层 ChatPanel(B) 残留「正在看 B」假象、
      // 返回 B 时 activeChat=0 误恢复通知、双 ChatPanel 实例重复已读上报。
      // clear() 只保留当前页 + replaceUrl 重建唯一 Index（沿 READY 分支的清栈惯例，
      // 被销毁页面经各自 aboutToDisappear 解除接线），再 push 目标会话——结果恒为 [Index, ChatPage]。
      if (Number.parseInt(router.getLength()) > 1) {
        router.clear();
        router.replaceUrl({ url: 'pages/Index' });
      }
      const params: Record<string, Object> = { 'chatId': chatId };
      router.pushUrl({ url: PAGE_CHAT, params: params }).catch((err: Error): void => {
        console.error(`route to chat failed: ${err.message}`);
      });
      return;
    }
    // md/lg：设置页/登录流程页等子页面在栈上时先回本页（Index 为栈底，单次 back 即达）
    if (Number.parseInt(router.getLength()) > 1) {
      router.back();
    }
    this.selectedChatId = chatId;
    this.selectedChatTitle = ChatListStore.getInstance().getTitle(chatId);
    this.selectedChatIsForum = ChatListStore.getInstance().isForumChat(chatId);
    this.selectedThreadId = 0;
    this.refreshChatStatus();
    this.refreshChatPinned();
  }

  /**
   * 消费通知点击暂存的会话（取出即清，pending 置 0 后重复调用天然无副作用）。
   * 未登录直接 return 不消费（复审 HIGH-1）：冷启动点击通知常早于登录完成到达，此时取出
   * 会因 openNotificationChat 的登录守卫静默丢弃——保留 pending 至 authState READY 再消费。
   */
  private applyPendingNotificationChat(): void {
    if (!this.loggedIn) {
      return;
    }
    const chatId: number = NotificationService.getInstance().consumePendingChatId();
    if (chatId !== 0) {
      this.openNotificationChat(chatId);
    }
  }

  build() {
    Column() {
      if (this.themeRev % 2 === 0) {
        this.pageRoot()
      } else {
        this.pageRoot()
      }
    }
      .width('100%')
      .height('100%')
  }

  @Builder
  pageRoot() {
    Row() {
      this.chatListColumn()
      if (this.breakpoint !== Breakpoint.SM) {
        this.chatArea()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.CHAT_BG)
  }

  // 列表顶栏（md/lg）：汉堡菜单 + 搜索框，几何对齐 tdesktop dialogs 顶栏（高 54，搜索胶囊 35、x 66..列宽-15）
  @Builder
  listTopBar() {
    Row() {
      // 汉堡菜单：图标 22 宽、条高 2、间距 5，图标左缘 25（实测桌面端 x 25..50）
      Column({ space: ChatMetrics.MENU_BAR_GAP }) {
        Rect({ width: ChatMetrics.MENU_ICON_W, height: ChatMetrics.MENU_BAR_H }).fill(ChatUi.TEXT_SECONDARY)
        Rect({ width: ChatMetrics.MENU_ICON_W, height: ChatMetrics.MENU_BAR_H }).fill(ChatUi.TEXT_SECONDARY)
        Rect({ width: ChatMetrics.MENU_ICON_W, height: ChatMetrics.MENU_BAR_H }).fill(ChatUi.TEXT_SECONDARY)
      }
      .width(ChatMetrics.SEARCH_LEFT)
      .height(ChatMetrics.TOP_BAR_HEIGHT)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 25 })
      .justifyContent(FlexAlign.Center)
      .bindMenu(this.settingsMenu())

      TextInput({ text: this.searchText, placeholder: $r('app.string.search_placeholder') })
        .layoutWeight(1)
        .height(ChatMetrics.SEARCH_HEIGHT)
        .borderRadius(ChatMetrics.SEARCH_RADIUS)
        .backgroundColor(ChatUi.SEARCH_BG)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .fontSize(14)
        .placeholderColor(ChatUi.TEXT_SECONDARY)
        .placeholderFont({ size: 14 })
        .padding({ left: 14, right: 14 })
        .onChange((value: string): void => {
          this.searchText = value;
          this.dataSource.setKeyword(value);
          this.refreshVisibleCount();
          this.scheduleServerSearch(value);
        })
    }
    .width('100%')
    .height(ChatMetrics.TOP_BAR_HEIGHT)
    .padding({ right: ChatMetrics.SEARCH_RIGHT })
    .alignItems(VerticalAlign.Center)
  }

  // 顶部标题栏（仅 sm：导航条收纳，设置入口保留）
  @Builder
  smTopBar() {
    Row() {
      Text('Telegram')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(ChatUi.TEXT_PRIMARY)
      Blank()
      // 最小化按钮
      Text('─')
        .fontSize(18)
        .fontColor(ChatUi.TEXT_SECONDARY)
        .width(36)
        .height(36)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.minimizeWindow();
        })
      Text('···')
        .fontSize(18)
        .fontColor(ChatUi.TEXT_SECONDARY)
        .width(36)
        .height(36)
        .textAlign(TextAlign.Center)
        .bindMenu(this.settingsMenu())
    }
    .width('100%')
    .height(54)
    .padding({ left: 16, right: 10 })
    .alignItems(VerticalAlign.Center)
  }

  // 会话列表列（sm 全宽 / md、lg 按 0.3125 比例，最小 260）
  @Builder
  chatListColumn() {
    if (this.archivedOpen) {
      this.archivedPanel()
    } else {
    Column() {
      if (this.breakpoint === Breakpoint.SM) {
        this.smTopBar()
      } else {
        this.listTopBar()
      }

      if (this.breakpoint === Breakpoint.SM) {
        // sm：搜索框独立一行（移动端形态维持既有视觉）
        TextInput({ text: this.searchText, placeholder: $r('app.string.search_placeholder') })
          .width('92%')
          .height(44)
          .borderRadius(22)
          .backgroundColor(ChatUi.SEARCH_BG)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .fontSize(14)
          .placeholderColor(ChatUi.TEXT_SECONDARY)
          .placeholderFont({ size: 14 })
          .padding({ left: 14, right: 14 })
          .margin({ top: 10, bottom: 6 })
          .onChange((value: string): void => {
            this.searchText = value;
            this.dataSource.setKeyword(value);
            this.refreshVisibleCount();
            this.scheduleServerSearch(value);
          })
      }

      // F15：文件夹 tab 栏（有文件夹且未在搜索时显示）
      if (this.folders.length > 0 && this.searchText.length === 0) {
        this.folderTabs()
      }

      // F15：有归档会话时在列表上方给入口（搜索中不显示，避免与结果混排）
      if (this.searchText.length === 0 && this.archivedCount > 0) {
        this.archivedEntryRow()
      }

      if (this.visibleCount === 0) {
        this.listEmptyState()
      } else {
        List({ space: 0 }) {
          LazyForEach(this.dataSource, (item: ChatRowModel) => {
            ListItem() {
              this.chatRow(item)
            }
            // key 含内容签名：内容变化的行重建（否则仅按 chatId 移动节点，标记/菜单不刷新）
          }, (item: ChatRowModel) => `${item.chatId}_${item.sig}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.None)
        // 滚动到底自动分页（loadChats；全部加载后仓库侧自动熔断）
        .onReachEnd((): void => {
          ChatListStore.getInstance().loadMore();
        })
      }
    }
    .width(this.breakpoint === Breakpoint.SM
      ? '100%'
      : `${ChatMetrics.LIST_WIDTH_RATIO * 100}%`)
    .constraintSize({ minWidth: this.breakpoint === Breakpoint.SM ? 0 : ChatMetrics.LIST_MIN_WIDTH })
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
    .padding(this.breakpoint === Breakpoint.SM
      ? { left: 0, right: 0 }
      : { left: ChatMetrics.LIST_SIDE_INSET, right: ChatMetrics.LIST_SIDE_INSET })
    .alignItems(HorizontalAlign.Center)
    }
  }

  // 空态：搜索无结果 / 未登录认证阶段提示
  @Builder
  listEmptyState() {
    Column() {
      if (this.dataSource.getKeyword().length > 0) {
        Text('未找到匹配会话')
          .fontSize(13)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .opacity(0.7)
      } else {
        Text($r('app.string.chat_list_empty'))
          .fontSize(13)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .opacity(0.7)
        // M2 登录链路验证期：非登录态在列表区提示当前认证阶段
        if (!this.loggedIn && this.authStateText.length > 0) {
          Text(`认证阶段: ${this.authStateText}`)
            .fontSize(11)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .opacity(0.5)
            .margin({ top: 8 })
        }
      }
    }
    .layoutWeight(1)
    .width('100%')
    .justifyContent(FlexAlign.Center)
  }

  /** 行高亮态（md/lg）：选中 > 按压 > 悬停 > 透明（tdesktop dialogsBgActive/BgOver） */
  private rowHighlight(item: ChatRowModel): ResourceColor {
    if (this.breakpoint === Breakpoint.SM) {
      return Color.Transparent;
    }
    if (this.selectedChatId === item.chatId) {
      return ChatUi.LIST_ROW_ACTIVE;
    }
    if (this.pressedChatId === item.chatId) {
      return ChatUi.ROW_PRESSED_BG;
    }
    if (this.hoveredChatId === item.chatId) {
      return ChatUi.LIST_ROW_HOVER;
    }
    return Color.Transparent;
  }

  /** F15 文件夹 tab 栏（搜索框下方；「全部」+ 自定义文件夹，选中态下划线 + 高亮字） */
  @Builder
  folderTabs() {
    Row({ space: 0 }) {
      this.folderTab(0, '全部')
      ForEach(this.folders, (folder: ChatFolder) => {
        this.folderTab(folder.id, folder.title.length > 0 ? folder.title : `文件夹${folder.id}`)
      }, (folder: ChatFolder) => `folder_${folder.id}`)
    }
    .width('100%')
    .height(38)
    .padding({ left: 6, right: 6 })
    .alignItems(VerticalAlign.Center)
  }

  /** 文件夹未读（读 unreadRev 建立 build 依赖：未读变化即刷新 tab 角标） */
  private folderUnreadOf(folderId: number): number {
    if (this.unreadRev < 0) {
      return 0;
    }
    return ChatListStore.getInstance().folderUnreadTotal(folderId);
  }

  @Builder
  folderTab(folderId: number, label: string) {
    Column() {
      Blank()
      Row({ space: 4 }) {
        Text(label)
          .fontSize(14)
          .fontWeight(this.activeFolderId === folderId ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.activeFolderId === folderId ? ChatUi.ACCENT : ChatUi.TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.folderUnreadOf(folderId) > 0) {
          // 紧凑未读角标（38 高 tab 内，字号/高度较提列表角标收一档）
          Text(this.folderUnreadOf(folderId) > 99 ? '99+' : `${this.folderUnreadOf(folderId)}`)
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .constraintSize({ minWidth: 16 })
            .height(16)
            .borderRadius(8)
            .textAlign(TextAlign.Center)
            .padding({ left: 4, right: 4 })
            .backgroundColor(ChatUi.BADGE_BG)
        }
      }
      .alignItems(VerticalAlign.Center)
      Blank()
      // 选中下划线（官方为 3 高的圆角条，宽度贴合文字）
      Row()
        .height(3)
        .width('100%')
        .borderRadius(1.5)
        .backgroundColor(this.activeFolderId === folderId ? ChatUi.ACCENT : Color.Transparent)
    }
    .layoutWeight(label.length > 6 ? 2 : 1)
    .height(38)
    .padding({ left: 6, right: 6 })
    .onClick((): void => {
      ChatListStore.getInstance().setActiveFolder(folderId);
      this.syncFolders();
    })
  }

  /** F15 归档入口行（有归档会话时置于列表上方，官方为列表首行） */
  @Builder
  archivedEntryRow() {
    Row({ space: 12 }) {
      SymbolGlyph($r('sys.symbol.archivebox'))
        .fontSize(20)
        .fontColor([ChatUi.TEXT_SECONDARY])
        .width(ChatMetrics.ROW_AVATAR)
      Text('已归档会话')
        .fontSize(15)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .layoutWeight(1)
      if (this.archivedUnread > 0) {
        // 官方归档入口：未读聚合角标（dialogsUnread* 同款）
        Text(this.archivedUnread > 99 ? '99+' : `${this.archivedUnread}`)
          .fontSize(ChatMetrics.BADGE_FONT)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .constraintSize({ minWidth: ChatMetrics.BADGE_MIN_WIDTH })
          .height(ChatMetrics.BADGE_HEIGHT)
          .borderRadius(ChatMetrics.BADGE_RADIUS)
          .textAlign(TextAlign.Center)
          .padding({ left: ChatMetrics.BADGE_PAD_H, right: ChatMetrics.BADGE_PAD_H })
          .backgroundColor(ChatUi.BADGE_BG)
      }
      Text(`${this.archivedCount}`)
        .fontSize(13)
        .fontColor(ChatUi.TEXT_SECONDARY)
    }
    .width('100%')
    .height(ChatMetrics.ROW_HEIGHT)
    .padding({ left: ChatMetrics.ROW_PAD_H, right: 14 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.openArchived();
    })
  }

  /** F15 归档会话面板（占满列表列；返回按钮回主列表） */
  @Builder
  archivedPanel() {
    Column() {
      Row({ space: 12 }) {
        BackIcon({ iconSize: 20, iconColor: ChatUi.TEXT_PRIMARY })
          .width(32)
          .height(32)
          .onClick((): void => {
            this.archivedOpen = false;
          })
        Text('已归档会话')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
        Blank()
      }
      .width('100%')
      .height(54)
      .padding({ left: 14, right: 12 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(ChatUi.LIST_BG)

      if (this.archivedRows.length === 0) {
        Text('没有已归档的会话')
          .fontSize(13)
          .fontColor(ChatUi.TEXT_SECONDARY)
          .margin({ top: 40 })
      } else {
        List({ space: 0 }) {
          ForEach(this.archivedRows, (item: ChatRowModel) => {
            ListItem() {
              this.chatRow(item)
            }
            .onClick((): void => {
              this.openChat(item);
            })
          }, (item: ChatRowModel) => `arc_${item.chatId}_${item.sig}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        // 归档列表分页（loadChats chatListArchive；仓库侧 404 熔断）
        .onReachEnd((): void => {
          ChatListStore.getInstance().loadMoreArchive();
        })
      }
    }
    .width(this.breakpoint === Breakpoint.SM ? '100%' : '31.25%')
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }

  // 会话行：头像（三级渐进 + 在线绿点）+ 标题 + 预览 + 相对时间 + 未读角标 + 置顶/静音标记
  // 几何对齐 tdesktop defaultDialogRow：高 62、头像 46 距顶 8、文字列左 68（=列内边距 10 + 46 + 12）、
  // 标题行顶 10、预览行顶 34
  @Builder
  chatRow(item: ChatRowModel) {
    Row() {
      ChatAvatar({
        chatId: item.chatId,
        title: item.title,
        avatarFileId: item.avatarFileId,
        avatarMini: item.avatarMini,
        online: item.online,
        avatarSize: ChatMetrics.ROW_AVATAR
      })
        .margin({ top: ChatMetrics.ROW_AVATAR_TOP })

      Column() {
        Row() {
          Text(item.title)
            .fontSize(ChatMetrics.ROW_TITLE_FONT)
            .fontWeight(FontWeight.Medium)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(item.timeText)
            .fontSize(ChatMetrics.ROW_TIME_FONT)
            .fontColor(ChatUi.LIST_TIME) // dialogsDateFg
            .margin({ left: 8 })
        }
        .width('100%')
        .height(ChatMetrics.ROW_NAME_HEIGHT)
        .alignItems(VerticalAlign.Center)

        Row() {
          // 草稿优先（M6-1）：本地红前缀 > 云端灰前缀 > last_message 预览
          if (item.draftLocal.length > 0) {
            Text('草稿：')
              .fontSize(ChatMetrics.ROW_SUBTITLE_FONT)
              .fontColor(ChatUi.DRAFT_LOCAL)
            Text(item.draftLocal)
              .fontSize(ChatMetrics.ROW_SUBTITLE_FONT)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          } else if (item.draftCloud.length > 0) {
            Text('草稿：')
              .fontSize(ChatMetrics.ROW_SUBTITLE_FONT)
              .fontColor(ChatUi.TEXT_SECONDARY)
            Text(item.draftCloud)
              .fontSize(ChatMetrics.ROW_SUBTITLE_FONT)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          } else {
            Text(item.preview)
              .fontSize(ChatMetrics.ROW_SUBTITLE_FONT)
              .fontColor(ChatUi.LIST_PREVIEW) // dialogsTextFg
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          if (item.muted) {
            Text('静音')
              .fontSize(11)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .margin({ left: 8 })
          }
          if (item.pinned) {
            Text('置顶')
              .fontSize(11)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .margin({ left: 8 })
          }
          if (item.unreadText.length > 0) {
            Text(item.unreadText)
              .fontSize(ChatMetrics.BADGE_FONT)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .constraintSize({ minWidth: ChatMetrics.BADGE_MIN_WIDTH })
              .height(ChatMetrics.BADGE_HEIGHT)
              .borderRadius(ChatMetrics.BADGE_RADIUS)
              .textAlign(TextAlign.Center)
              .padding({ left: ChatMetrics.BADGE_PAD_H, right: ChatMetrics.BADGE_PAD_H })
              // 静音会话未读角标置灰（官方 dialogsUnreadBgMuted #3e546a）
              .backgroundColor(item.muted ? ChatUi.BADGE_MUTED_BG : ChatUi.BADGE_BG)
              .margin({ left: 8 })
          } else if (item.markedAsUnread) {
            // 标为未读且无未读计数：官方画 8px 圆点而非数字角标（dialogs_layout PaintBadges）
            Row()
              .width(ChatMetrics.BADGE_DOT)
              .height(ChatMetrics.BADGE_DOT)
              .borderRadius(ChatMetrics.BADGE_DOT / 2)
              .backgroundColor(item.muted ? ChatUi.BADGE_MUTED_BG : ChatUi.BADGE_BG)
              .margin({ left: 8 })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: ChatMetrics.ROW_TEXT_TOP - ChatMetrics.ROW_NAME_TOP - ChatMetrics.ROW_NAME_HEIGHT })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: ChatMetrics.ROW_TEXT_SKIP, top: ChatMetrics.ROW_NAME_TOP })
    }
    .width('100%')
    .height(ChatMetrics.ROW_HEIGHT)
    .backgroundColor(this.rowHighlight(item))
    .borderRadius(this.breakpoint === Breakpoint.SM ? 0 : ChatMetrics.ROW_PILL_RADIUS)
    .padding({ left: ChatMetrics.ROW_PAD_H, right: ChatMetrics.ROW_PAD_H })
    .alignItems(VerticalAlign.Top)
    .onClick((): void => {
      this.openChat(item);
    })
    .onHover((isHover: boolean): void => {
      this.hoveredChatId = isHover ? item.chatId : 0;
    })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.pressedChatId = item.chatId;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        if (this.pressedChatId === item.chatId) {
          this.pressedChatId = 0;
        }
      }
    })
    // 会话操作菜单（M5）：长按（触屏/触控板）与右键（PC 鼠标）双入口，同一份菜单
    .bindContextMenu(chatRowMenuBuilder(item, this.rowMenuHandlers()), ResponseType.LongPress)
    .bindContextMenu(chatRowMenuBuilder(item, this.rowMenuHandlers()), ResponseType.RightClick)
  }

  /** F03 顶栏菜单展开态（isShow 模式需要自己维护，ArkUI 回调不支持双向绑定） */
  /** 静音时长选择（官方为二级子菜单；ArkUI Menu 不支持嵌套，退化为对话框） */
  private muteDialog: CustomDialogController = new CustomDialogController({
    builder: MuteDurationDialog({
      onPick: (seconds: number): void => {
        ChatListStore.getInstance().setMuteFor(this.selectedChatId, seconds);
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true
  });

  /** 会话菜单宿主回调（F04：确认框与资料页跳转需要页面上下文） */
  private rowMenuHandlers(): ChatRowMenuHandlers {
    const handlers: ChatRowMenuHandlers = new ChatRowMenuHandlers();
    handlers.onDelete = (item: ChatRowModel): void => {
      this.confirmDeleteChat(item);
    };
    handlers.onClearHistory = (item: ChatRowModel): void => {
      this.confirmClearHistory(item);
    };
    handlers.onLeave = (item: ChatRowModel): void => {
      this.confirmLeaveChat(item);
    };
    handlers.onOpenProfile = (item: ChatRowModel): void => {
      openChatProfile(item.chatId, item.chatKind); // F18：群类进群信息页，私聊进资料页
    };
    return handlers;
  }

  /** F15：文件夹 tab 与当前选择同步到 @State（getter 不参与脏检查，必须落状态） */
  private syncFolders(): void {
    const store: ChatListStore = ChatListStore.getInstance();
    this.folders = store.getFolders().slice();
    this.activeFolderId = store.getActiveFolderId();
  }

  /** F15：重建归档面板行模型 */
  private reloadArchived(): void {
    const ids: Array<number> = ChatListStore.getInstance().getArchivedIds();
    const rows: Array<ChatRowModel> = [];
    for (const chatId of ids) {
      const chat: Record<string, Object> | undefined = ChatListStore.getInstance().getChat(chatId);
      if (chat !== undefined) {
        rows.push(ChatUi.buildRow(chat));
      }
    }
    this.archivedRows = rows;
  }

  private openArchived(): void {
    this.reloadArchived();
    this.archivedOpen = true;
  }

  /** 当前会话的行模型（F03：顶栏菜单与列表行共用同一份状态/文案来源） */
  private currentChatRow(): ChatRowModel {
    const chat: Record<string, Object> | undefined = ChatListStore.getInstance().getChat(this.selectedChatId);
    return chat === undefined ? new ChatRowModel() : ChatUi.buildRow(chat);
  }

  /** 顶栏菜单宿主回调（Index / ChatPage 共用 buildChatTopMenuHandlers） */
  private topMenuHandlers(): ChatTopMenuHandlers {
    return buildChatTopMenuHandlers(this.getUIContext(), (): void => {
      this.muteDialog.open();
    });
  }

  /** 清空历史二次确认（保留会话本身；文案与动作见 ChatMenuConfirm） */
  private confirmClearHistory(item: ChatRowModel): void {
    showClearHistoryConfirm(this.getUIContext(), item);
  }

  /** 退出群/频道二次确认 */
  private confirmLeaveChat(item: ChatRowModel): void {
    showLeaveConfirm(this.getUIContext(), item);
  }

  /** 删除会话二次确认（私聊删除对话 / 普通群清空并退出） */
  private confirmDeleteChat(item: ChatRowModel): void {
    showDeleteChatConfirm(this.getUIContext(), item);
  }

  /** F19：当前话题标题（话题列表未拉到时回退群名） */
  private topicTitleOf(): string {
    const topics: Array<TopicRow> = TopicListStore.getInstance().getTopics();
    for (const t of topics) {
      if (t.topicId === this.selectedThreadId) {
        return t.name;
      }
    }
    return this.selectedChatTitle;
  }

  /** 顶栏未实现功能提示（通话/视频通话，避免点了没反应；会话菜单已由 ChatTopMenu 实现） */
  private toastNotImplemented(name: string): void {
    promptAction.showToast({ message: `${name}暂未实现`, duration: 1500 });
  }

  // 右侧聊天区（md/lg）：空态欢迎 / ChatPanel 内嵌（M3 组件化，消息流+输入区与 sm 复用）
  @Builder
  chatArea() {
    Column() {
      if (this.selectedChatId !== 0) {
        Row() {
          // F19：forum 话题视图返回话题列表（话题列表视图本身不显示返回键）
          if (this.selectedChatIsForum && this.selectedThreadId > 0) {
            BackIcon({ iconSize: 20, iconColor: ChatUi.TEXT_PRIMARY })
              .width(32)
              .height(32)
              .margin({ right: 6 })
              .onClick((): void => {
                this.selectedThreadId = 0;
              })
          }
          Column({ space: 1 }) {
            Text(this.selectedChatIsForum && this.selectedThreadId > 0 ? this.topicTitleOf() : this.selectedChatTitle)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .onClick((): void => {
                router.pushUrl({ url: 'pages/ProfilePage', params: { 'chatId': this.selectedChatId } as Record<string, Object> }).catch((): void => {
                });
              })
            if (this.chatStatusLine.length > 0) {
              Text(this.chatStatusLine)
                .fontSize(13)
                .fontColor(this.chatStatusLine === '在线' ? ChatUi.ONLINE_FG : ChatUi.STATUS_FG)
                .maxLines(1)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          // 顶栏右侧四按钮（对齐官方：搜索 / 通话 / 视频 / 更多，图标色 #6C7883）
          Row({ space: 2 }) {
            Column() {
              SymbolIcon({ symbol: $r('sys.symbol.magnifyingglass'), iconSize: 18, iconColor: ChatUi.ICON_FG })
            }
            .width(36)
            .height(36)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .onClick((): void => {
              this.chatSearchOpen = !this.chatSearchOpen;
            })
            Column() {
              SymbolIcon({ symbol: $r('sys.symbol.phone_fill'), iconSize: 18, iconColor: ChatUi.ICON_FG })
            }
            .width(36)
            .height(36)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .onClick((): void => {
              this.toastNotImplemented('通话');
            })
            Column() {
              SymbolIcon({ symbol: $r('sys.symbol.video'), iconSize: 20, iconColor: ChatUi.ICON_FG })
            }
            .width(36)
            .height(36)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .onClick((): void => {
              this.toastNotImplemented('视频通话');
            })
            Column() {
              MoreIcon({ iconSize: 18, iconColor: ChatUi.ICON_FG })
            }
            .width(36)
            .height(36)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            // F03：顶栏「⋯」会话菜单（与列表长按菜单同一动作集，顺序按官方 History section）；
            // isShow 版 bindMenu 需自行触发，静音时长菜单挂在同一按钮的第二个锚点上
            .bindMenu(chatTopMenuBuilder(this.currentChatRow(), this.topMenuHandlers()),
              { placement: Placement.BottomRight })
          }
          .margin({ right: -6 })
        }
        .width('100%')
        .height(54)
        .padding({ left: 16, right: 16 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(ChatUi.LIST_BG)

        if (this.chatPinnedId !== 0 && !(this.selectedChatIsForum && this.selectedThreadId === 0)) {
          Row({ space: 8 }) {
            Text('置顶')
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(ChatUi.ACCENT)
            Text(this.chatPinnedPreview.length > 0 ? this.chatPinnedPreview : '消息')
              .fontSize(13)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .height(36)
          .padding({ left: 16, right: 16 })
          .alignItems(VerticalAlign.Center)
          .backgroundColor(ChatUi.PINNED_BG)
          .onClick((): void => {
            this.chatJumpRequest = this.chatPinnedId;
          })
        }

        if (this.selectedChatIsForum && this.selectedThreadId === 0) {
          // F19：forum 话题列表（右栏内嵌，tdesktop 同构——话题列表就是主区内容）
          ForumTopicsPanel({
            chatId: this.selectedChatId,
            onTopicSelected: (topicId: number): void => {
              this.selectedThreadId = topicId;
            }
          })
            .layoutWeight(1)
        } else {
          ChatPanel({
            chatId: this.selectedChatId,
            threadId: this.selectedThreadId,
          showSearch: $chatSearchOpen,
          panelKind: $chatPanelKind,
          jumpRequest: this.chatJumpRequest,
          chatPinnedId: this.chatPinnedId,
          onJumpConsumed: (): void => {
            this.chatJumpRequest = 0;
          },
          onPinAction: (): void => {
            this.refreshChatPinned();
          }
        })
        }
      } else {
        Column() {
          Blank()
          Image($r('app.media.tg_plane'))
            .width(56)
            .height(56)
            .fillColor(ChatUi.ACCENT)
            .opacity(0.85)
          if (this.loggedIn) {
            Text('已登录 Telegram')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .margin({ top: 16 })
            Text('在左侧选择一个会话')
              .fontSize(13)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .margin({ top: 6 })
          } else {
            Text($r('app.string.chat_area_placeholder'))
              .fontSize(16)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .margin({ top: 16 })
          }
          Text(this.tdStatusText)
            .fontSize(13)
            .fontColor(this.tdConnected ? ChatUi.ACCENT : '#FF6B6B')
            .opacity(0.9)
            .margin({ top: 8 })
          Blank()
        }
        .width('100%')
        .height('100%')
      }
    }
    .layoutWeight(1)
    .height('100%')
    .backgroundColor(ChatUi.CHAT_BG)
  }

  /** 最小化窗口到任务栏（而非关闭） */
  private minimizeWindow(): void {
    try {
      const windowStage = AppStorage.get('windowStage') as window.WindowStage;
      if (windowStage !== undefined && windowStage !== null) {
        const mainWindow: window.Window = windowStage.getMainWindowSync();
        mainWindow.minimize();
        hilog.info(0x0011, 'Index', 'window minimized by user button');
      }
    } catch (err) {
      hilog.error(0x0011, 'Index', 'minimizeWindow failed: %{public}s', JSON.stringify(err));
    }
  }
}
