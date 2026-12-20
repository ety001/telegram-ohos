/**
 * 头像组件（M6-4 起；2026-12 统一：会话列表/资料页/群资料/成员行/转发选择器/消息发送者共用）。
 * 三级渐进渲染：
 * 1. 大图（可选 avatarBigFileId，PHOTO 优先级）> 小图（avatarFileId，THUMBNAIL 优先级）下载完成 → 真图；
 * 2. minithumbnail（base64 JPEG data URI）先行显示；
 * 3. 首字母色环占位（chatId hash 取色；空标题回退 emptyLetter）。
 * 在线绿点（右下角）：私聊 userStatusOnline 时叠加（online prop 由行模型传入）。
 * 刷新：订阅 FileDownloadStore；源字段为 @Prop+@Watch——资料页/群资料在页面生命周期内
 * 可能收到 updateChatPhoto 新 id（无 key 重建），必须由组件自行响应并重新下载。
 */
import { ChatUi } from '../pages/ChatUi';
import { FileDownloadStore, DownloadPriority } from '../core/FileDownloadStore';

/** 在线绿点色（叠加在头像右下角描边圆） */
const ONLINE_DOT_COLOR: string = '#85DE85'; // historyPeer2NameFg 绿（tdesktop 在线语义）

@Component
export struct ChatAvatar {
  @Prop @Watch('onSourceChanged') chatId: number = 0;
  @Prop @Watch('onSourceChanged') title: string = '';
  /** 头像小图 file id（0 = 无头像图，直接走占位链） */
  @Prop @Watch('onSourceChanged') avatarFileId: number = 0;
  /** 头像大图 file id（0 = 无大图；有值时优先于小图渲染） */
  @Prop @Watch('onSourceChanged') avatarBigFileId: number = 0;
  /** minithumbnail 裸 base64（空串跳过） */
  @Prop @Watch('onSourceChanged') avatarMini: string = '';
  /** 私聊在线（叠加绿点） */
  online: boolean = false;
  /** 圆形直径（vp） */
  avatarSize: number = 46;
  /** 大图存在时是否同时低优预载小图（资料页 big+small 双拉场景）；默认只拉大图 */
  warmSmallWithBig: boolean = false;
  /** 底色覆盖（空串 = chatId 取色；群聊发送者色等） */
  bgColor: string = '';
  /** 布局外框（0 = avatarSize；允许圆溢出 1vp 的行内占位场景传 33/34） */
  footprint: number = 0;
  /** 首字母字号（0 = avatarSize * 0.42） */
  letterFontSize: number = 0;
  /** 首字母字重 */
  letterWeight: FontWeight = FontWeight.Medium;
  /** 空标题回退字符 */
  emptyLetter: string = '#';

  @State ready: boolean = false;
  @State bigReady: boolean = false;
  @State imageSrc: string = '';

  private readonly fileObserver: (fileId: number) => void = (fileId: number): void => {
    if (fileId !== 0 && (fileId === this.avatarFileId || fileId === this.avatarBigFileId)) {
      this.refresh();
    }
  };

  aboutToAppear(): void {
    FileDownloadStore.getInstance().addObserver(this.fileObserver);
    this.refresh();
    this.ensureDownloads();
  }

  aboutToDisappear(): void {
    FileDownloadStore.getInstance().removeObserver(this.fileObserver);
  }

  /** 源字段变化（updateChatPhoto 等）：重算展示源并补下载 */
  onSourceChanged(): void {
    this.refresh();
    this.ensureDownloads();
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Stack({ alignContent: Alignment.Center }) {
        Circle({ width: this.avatarSize, height: this.avatarSize })
          .fill(this.bgColor.length > 0 ? this.bgColor : ChatUi.avatarColor(this.chatId))
        if (this.imageSrc.length > 0) {
          Image(this.imageSrc)
            .width(this.avatarSize)
            .height(this.avatarSize)
            .borderRadius(this.avatarSize / 2)
            .clip(true)
        } else {
          Text(ChatUi.avatarLetter(this.title, this.emptyLetter))
            .fontSize(this.letterFontSize > 0 ? this.letterFontSize : this.avatarSize * 0.42)
            .fontWeight(this.letterWeight)
            .fontColor('#FFFFFF')
        }
      }
      .width(this.avatarSize)
      .height(this.avatarSize)

      if (this.online) {
        // 在线绿点（对齐 tdesktop dialogs.style 实值）：
        //   dialogsOnlineBadgeSize = 10px（实心圆直径）
        //   dialogsOnlineBadgeStroke = 2px（透明描边 → 与头像之间的间隙）
        //   dialogsOnlineBadgeSkip = (0, 2px)（右贴边、下内缩 2px）
        // 因此：14vp 的「圆 + 2vp 间隙」外框，右缘允许溢出 2vp（间隙部分），下缘与头像齐平。
        Stack({ alignContent: Alignment.Center }) {
          Circle({ width: 14, height: 14 })
            .fill(ChatUi.LIST_BG)
          Circle({ width: 10, height: 10 })
            .fill(ONLINE_DOT_COLOR)
        }
        .width(14)
        .height(14)
        .offset({ x: 2, y: 0 })
      }
    }
    .width(this.footprint > 0 ? this.footprint : this.avatarSize)
    .height(this.footprint > 0 ? this.footprint : this.avatarSize)
  }

  /** 下载策略：大图 PHOTO；小图 THUMBNAIL（无大图/与大图同 id/显式 warm 时才拉） */
  private ensureDownloads(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    const big: number = this.avatarBigFileId;
    const small: number = this.avatarFileId;
    if (big !== 0 && big !== small && !store.isReady(big) && !store.isFailed(big)) {
      store.downloadFile(big, DownloadPriority.PHOTO, 0, 0);
    }
    const needSmall: boolean = big === 0 || big === small || this.warmSmallWithBig;
    if (small !== 0 && needSmall && !store.isReady(small) && !store.isFailed(small)) {
      store.downloadFile(small, DownloadPriority.THUMBNAIL, 0, 0);
    }
  }

  /** 当前展示源：大图真图 > 小图真图 > minithumbnail data URI > 空（占位字母） */
  private refresh(): void {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    this.bigReady = this.avatarBigFileId !== 0 && store.isReady(this.avatarBigFileId);
    this.ready = this.avatarFileId !== 0 && store.isReady(this.avatarFileId);
    if (this.bigReady) {
      this.imageSrc = store.getReadyUri(this.avatarBigFileId);
      return;
    }
    if (this.ready) {
      this.imageSrc = store.getReadyUri(this.avatarFileId);
      return;
    }
    this.imageSrc = this.avatarMini.length > 0 ? `data:image/jpeg;base64,${this.avatarMini}` : '';
  }
}
