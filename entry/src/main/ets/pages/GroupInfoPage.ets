/**
 * 群组/频道信息页（F18）：标题 + 类型 + 成员数 + 简介 + 成员列表 + 退出。
 *
 * 入口：会话顶栏菜单「查看群组 / 查看频道」（私聊仍进资料页）。
 * 数据：GroupInfoStore（getSupergroupFullInfo / getSupergroupMembers / getBasicGroupFullInfo）。
 * 本环境服务端请求超时 → 页面显示"加载失败 · 重试"，不做假数据。
 * 日志红线：简介与成员名不落日志。
 */
import { router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ChatUi, ChatMetrics } from './ChatUi';
import { ChatListStore } from '../core/ChatListStore';
import { FileDownloadStore, DownloadPriority } from '../core/FileDownloadStore';
import { GroupInfoStore, GroupInfoSnapshot, GroupMember } from '../core/GroupInfoStore';
import { BackIcon } from '../components/Icons';

const TAG: string = 'GroupInfoPage';
const LOG_DOMAIN: number = 0x0012;

@Entry
@Component
struct GroupInfoPage {
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  @State chatId: number = 0;
  @State info: GroupInfoSnapshot = new GroupInfoSnapshot();
  @State leaveConfirming: boolean = false;

  @State photoReady: boolean = false;
  @State photoSmallReady: boolean = false;

  /** 头像来源：大图就绪 > 小图就绪 > minithumbnail > 空（空则用首字母色块） */
  private avatarSrc(): string {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (this.photoReady && this.info.photoFileId !== 0) {
      const uri: string = store.getReadyUri(this.info.photoFileId);
      if (uri.length > 0) {
        return uri;
      }
    }
    if (this.photoSmallReady && this.info.photoSmallFileId !== 0) {
      const uri: string = store.getReadyUri(this.info.photoSmallFileId);
      if (uri.length > 0) {
        return uri;
      }
    }
    return this.info.photoMini.length > 0 ? `data:image/jpeg;base64,${this.info.photoMini}` : '';
  }

  private readonly fileObserver: (fileId: number) => void = (fileId: number): void => {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (fileId === this.info.photoFileId && fileId !== 0) {
      this.photoReady = store.isReady(fileId);
    } else if (fileId === this.info.photoSmallFileId && fileId !== 0) {
      this.photoSmallReady = store.isReady(fileId);
    }
  };

  /** 群头像下载（大图优先，未就绪先用小图） */
  private ensurePhoto(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const big: number = this.info.photoFileId;
    const small: number = this.info.photoSmallFileId;
    if (big !== 0 && !store.isReady(big) && !store.isFailed(big)) {
      store.downloadFile(big, DownloadPriority.PHOTO, 0, 0);
    }
    if (small !== 0 && big === 0 && !store.isReady(small) && !store.isFailed(small)) {
      store.downloadFile(small, DownloadPriority.THUMBNAIL, 0, 0);
    }
    this.photoReady = big !== 0 && store.isReady(big);
    this.photoSmallReady = small !== 0 && store.isReady(small);
  }

  private readonly observer: (chatId: number) => void = (chatId: number): void => {
    if (chatId !== this.chatId) {
      return;
    }
    const snapshot: GroupInfoSnapshot = GroupInfoStore.getInstance().get(this.chatId);
    // 快照是可变对象：赋新引用才会触发 @State 脏检查
    const copy: GroupInfoSnapshot = new GroupInfoSnapshot();
    copy.chatId = snapshot.chatId;
    copy.title = snapshot.title;
    copy.kind = snapshot.kind;
    copy.memberCount = snapshot.memberCount;
    copy.description = snapshot.description;
    copy.members = snapshot.members;
    copy.hasMore = snapshot.hasMore;
    copy.loadingMore = snapshot.loadingMore;
    copy.photoFileId = snapshot.photoFileId;
    copy.photoSmallFileId = snapshot.photoSmallFileId;
    copy.photoMini = snapshot.photoMini;
    copy.supergroupId = snapshot.supergroupId;
    copy.state = snapshot.state;
    this.info = copy;
    this.ensurePhoto();
  };

  aboutToAppear(): void {
    const params: Record<string, Object> | undefined =
      router.getParams() as Record<string, Object> | undefined;
    if (params !== undefined) {
      const idObj: Object | undefined = params['chatId'];
      if (typeof idObj === 'number') {
        this.chatId = idObj as number;
      }
    }
    GroupInfoStore.getInstance().addObserver(this.observer);
    FileDownloadStore.getInstance().addObserver(this.fileObserver);
    this.reload(false);
  }

  aboutToDisappear(): void {
    GroupInfoStore.getInstance().removeObserver(this.observer);
    FileDownloadStore.getInstance().removeObserver(this.fileObserver);
  }

  private reload(force: boolean): void {
    if (this.chatId === 0) {
      return;
    }
    const chat: Record<string, Object> | undefined = ChatListStore.getInstance().getChat(this.chatId);
    GroupInfoStore.getInstance().load(this.chatId, chat, force);
    this.observer(this.chatId);
  }

  private kindLabel(): string {
    if (this.info.kind === 'channel') {
      return '频道';
    }
    return this.info.kind === 'basicGroup' ? '群组' : '群组';
  }

  private subtitleText(): string {
    if (this.info.state === 'loading') {
      return '正在加载…';
    }
    if (this.info.state === 'error') {
      return '加载失败';
    }
    const count: number = this.info.memberCount;
    return count > 0 ? `${kindText(this.info.kind)} · ${formatCount(count)}` : kindText(this.info.kind);
  }

  private leaveLabel(): string {
    return this.info.kind === 'channel' ? '退出频道' : '退出群组';
  }

  build() {
    Column() {
      // 顶栏：返回 + 标题
      Row({ space: 12 }) {
        BackIcon({ iconSize: 20, iconColor: ChatUi.TEXT_PRIMARY })
          .width(32)
          .height(32)
          .onClick((): void => {
            router.back();
          })
        Text(this.info.kind === 'channel' ? '频道信息' : '群组信息')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .layoutWeight(1)
      }
      .width('100%')
      .height(52)
      .padding({ left: 12, right: 16 })
      .alignItems(VerticalAlign.Center)

      List({ space: 0 }) {
        // 概览：头像块（首字母）+ 标题 + 类型·成员数
        ListItem() {
          Column() {
            Stack({ alignContent: Alignment.Center }) {
              if (this.avatarSrc().length > 0) {
                Image(this.avatarSrc())
                  .width(84)
                  .height(84)
                  .borderRadius(42)
                  .objectFit(ImageFit.Cover)
              } else {
                Circle({ width: 84, height: 84 })
                  .fill(ChatUi.avatarColor(this.chatId))
                Text(this.initialOf(this.info.title))
                  .fontSize(34)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
              }
            }
            Text(this.info.title.length > 0 ? this.info.title : '—')
              .fontSize(19)
              .fontWeight(FontWeight.Medium)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .maxLines(2)
              .textAlign(TextAlign.Center)
              .margin({ top: 10 })
            Text(this.subtitleText())
              .fontSize(14)
              .fontColor(this.info.state === 'error' ? ChatUi.BUBBLE_ERROR : ChatUi.TEXT_SECONDARY)
              .margin({ top: 4 })
            if (this.info.state === 'error') {
              Text('重试')
                .fontSize(14)
                .fontColor(ChatUi.ACCENT)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .margin({ top: 6 })
                .onClick((): void => {
                  this.reload(true);
                })
            }
          }
          .width('100%')
          .padding({ top: 18, bottom: 14 })
          .alignItems(HorizontalAlign.Center)
        }

        // 简介
        if (this.info.description.length > 0) {
          ListItem() {
            Column() {
              Text('简介')
                .fontSize(13)
                .fontColor(ChatUi.TEXT_SECONDARY)
                .width('100%')
              Text(this.info.description)
                .fontSize(14)
                .lineHeight(20)
                .fontColor(ChatUi.TEXT_PRIMARY)
                .width('100%')
                .margin({ top: 6 })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .alignItems(HorizontalAlign.Start)
          }
        }

        // 成员
        if (this.info.members.length > 0) {
          ListItem() {
            Row() {
              Text('成员')
                .fontSize(13)
                .fontColor(ChatUi.TEXT_SECONDARY)
                .layoutWeight(1)
              Text(`${formatCount(this.info.memberCount)}`)
                .fontSize(13)
                .fontColor(ChatUi.TEXT_SECONDARY)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 6 })
          }
          ForEach(this.info.members, (member: GroupMember) => {
            ListItem() {
              Row({ space: 12 }) {
                Stack({ alignContent: Alignment.Center }) {
                  Circle({ width: 36, height: 36 })
                    .fill(ChatUi.avatarColor(member.userId))
                  Text(this.initialOf(member.name))
                    .fontSize(15)
                    .fontColor('#FFFFFF')
                }
                Column() {
                  Text(member.name.length > 0 ? member.name : '—')
                    .fontSize(15)
                    .fontColor(ChatUi.TEXT_PRIMARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (member.role.length > 0) {
                    Text(member.role)
                      .fontSize(12)
                      .fontColor(ChatUi.ACCENT)
                      .margin({ top: 2 })
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')
              .height(52)
              .padding({ left: 16, right: 16 })
              .alignItems(VerticalAlign.Center)
            }
          }, (member: GroupMember) => `m_${member.userId}`)
        } else if (this.info.state === 'ready' && this.info.memberCount > 0) {
          ListItem() {
            Text('成员列表加载失败')
              .fontSize(13)
              .fontColor(ChatUi.TEXT_SECONDARY)
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          }
        }

        // 成员分页：还有更多 → 滚到底自动拉下一页（点击兜底）
        if (this.info.hasMore) {
          ListItem() {
            Text(this.info.loadingMore ? '正在加载…' : '加载更多成员')
              .fontSize(14)
              .fontColor(ChatUi.ACCENT)
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 12, bottom: 12 })
              .onClick((): void => {
                GroupInfoStore.getInstance().loadMoreMembers(this.chatId);
              })
              .onAppear((): void => {
                // 进入视口即请求下一页（官方无限滚动）
                GroupInfoStore.getInstance().loadMoreMembers(this.chatId);
              })
          }
        }

        // 退出
        ListItem() {
          Text(this.leaveLabel())
            .fontSize(15)
            .fontColor(ChatUi.BUBBLE_ERROR)
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .margin({ top: 8 })
            .onClick((): void => {
              this.leaveConfirming = true;
            })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .divider({ strokeWidth: 0.5, color: ChatUi.DIVIDER, startMargin: 64, endMargin: 0 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.CHAT_BG)
    .bindContentCover($$this.leaveConfirming, this.leaveConfirmCover(), {
      modalTransition: ModalTransition.DEFAULT
    })
  }

  /** 覆盖层外壳：铺满 + 居中（bindContentCover 的内容默认左上对齐） */
  @Builder
  leaveConfirmCover() {
    Column() {
      this.leaveConfirm()
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#66000000')
  }

  /** 退出二次确认（官方：红色确认按钮 + 群名提示） */
  @Builder
  leaveConfirm() {
    Column() {
      Text(this.info.kind === 'channel' ? '退出频道' : '退出群组')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .margin({ top: 20 })
      Text(`确定要退出「${this.info.title}」吗？退出后将不再接收该${this.kindLabel()}的消息。`)
        .fontSize(14)
        .lineHeight(20)
        .fontColor(ChatUi.TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
        .margin({ left: 24, right: 24, top: 10 })
      Row({ space: 12 }) {
        Text('取消')
          .fontSize(15)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .padding({ left: 20, right: 20, top: 9, bottom: 9 })
          .borderRadius(18)
          .backgroundColor(ChatUi.SEARCH_BG)
          .onClick((): void => {
            this.leaveConfirming = false;
          })
        Text(this.leaveLabel())
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .padding({ left: 20, right: 20, top: 9, bottom: 9 })
          .borderRadius(18)
          .backgroundColor(ChatUi.BUBBLE_ERROR)
          .onClick((): void => {
            this.leaveConfirming = false;
            hilog.info(LOG_DOMAIN, TAG, 'leave confirmed: chat=%{public}d', this.chatId);
            GroupInfoStore.getInstance().leave(this.chatId);
            router.back();
          })
      }
      .justifyContent(FlexAlign.Center)
      .margin({ top: 18, bottom: 20 })
    }
    .width('86%')
    .constraintSize({ maxWidth: 420 })
    .backgroundColor(ChatUi.LIST_BG)
    .borderRadius(16)
    .alignItems(HorizontalAlign.Center)
  }

  private initialOf(name: string): string {
    if (name.length === 0) {
      return '?';
    }
    return name.charAt(0).toUpperCase();
  }
}

function kindText(kind: string): string {
  return kind === 'channel' ? '频道' : '群组';
}

/** 成员数格式：官方 1.2K 口径（≥1000 用 K） */
function formatCount(count: number): string {
  if (count < 1000) {
    return `${count}`;
  }
  const thousands: number = Math.round(count / 100) / 10;
  return `${thousands}K`;
}
