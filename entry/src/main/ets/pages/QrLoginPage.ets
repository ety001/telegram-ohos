/**
 * QR 扫码登录页（F17）。
 *
 * 链路：LoginPage「二维码登录」→ requestQrCodeAuthentication → 状态机推进
 * authorizationStateWaitOtherDeviceConfirmation（rawState.link 为 tg:// QR 内容，服务端会
 * 频繁轮换）→ 本页订阅 onAuthState，每次该态到达都重新 createBarcode 重绘。
 * 扫码确认后状态机继续推进（ready / waitPassword），由 Index 既有路由接管（清栈回主页 /
 * 推 PasswordPage），本页零额外接线。
 *
 * QR 生成：Scan Kit generateBarcode.createBarcode（系统 API，QR_CODE → PixelMap）。
 * QR 卡片固定白底：二维码黑白对比度是扫描物理需求，不随主题。
 * 敏感信息：link（登录凭据）不打日志。
 */
import { router } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { generateBarcode, scanCore } from '@kit.ScanKit';
import { AuthService, AppAuthState } from '../core/AuthService';
import { AuthStateObserver } from '../core/AuthService';
import { AuthUi } from './AuthUi';

@Entry
@Component
struct QrLoginPage {
  /** F20：主题代次（ThemeStore.setMode 自增）；build 里按奇偶切换分支强制整页重挂载 */
  @StorageLink('uiThemeRev') themeRev: number = 0;

  @State qrPixelMap: image.PixelMap | null = null;
  @State errorText: string = '';
  /** link 是否已到达（超时判定用） */
  @State linkArrived: boolean = false;
  private timeoutTimer: number = -1;
  /** F17：TDLib 连接态（真实原因映射显示） */
  @StorageLink('tdConnectionState') connState: string = '';
  private authObserver: AuthStateObserver = (appState: string, rawState: Record<string, Object>): void => {
    if (appState === AppAuthState.WAIT_OTHER_DEVICE) {
      const linkObj: Object | undefined = rawState['link'];
      if (typeof linkObj === 'string' && (linkObj as string).length > 0) {
        this.linkArrived = true;
        this.renderQr(linkObj as string);
      }
    }
  };

  /** 连接态 → 用户文案（真实原因；未知态回退通用连接中） */
  private connectingLabel(): string {
    switch (this.connState) {
      case 'connectionStateWaitingForNetwork':
        return '等待网络——请检查代理/网络配置';
      case 'connectionStateConnectingToProxy':
        return '正在经代理连接…';
      case 'connectionStateConnecting':
        return '连接 TDLib 中…';
      case 'connectionStateUpdating':
        return '已连接，同步数据中…';
      default:
        return '连接 TDLib 中…';
    }
  }

  aboutToAppear(): void {
    AuthService.getInstance().onAuthState(this.authObserver);
    // F17：20s 无 link → 超时提示（多因网络/代理未通；官方 QR 页同款等待语义）
    this.timeoutTimer = setTimeout((): void => {
      if (!this.linkArrived && this.qrPixelMap === null) {
        this.errorText = '连接超时：请检查网络，或先在代理设置中配置代理后重试';
      }
    }, 20000);
  }

  aboutToDisappear(): void {
    AuthService.getInstance().offAuthState(this.authObserver);
    if (this.timeoutTimer >= 0) {
      clearTimeout(this.timeoutTimer);
      this.timeoutTimer = -1;
    }
  }

  /** link → QR PixelMap（失败置 errorText；link 属登录凭据不打日志） */
  private renderQr(link: string): void {
    generateBarcode.createBarcode(link, {
      scanType: scanCore.ScanType.QR_CODE,
      height: 480,
      width: 480
    }).then((pm: image.PixelMap): void => {
      this.qrPixelMap = pm;
      this.errorText = '';
    }).catch((): void => {
      this.errorText = '二维码生成失败，请重试';
    });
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
      // F38：页面底上移到根（整窗 windowBg 平铺）——背景涂在内层限宽列会在两侧露窗口默认底
      .backgroundColor(AuthUi.CARD_BG)
  }

  @Builder
  pageRoot() {
    Column({ space: 16 }) {
      Text('二维码登录')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(AuthUi.TEXT_PRIMARY)
      Text('用另一台已登录 Telegram 的设备扫描二维码，并在该设备上确认登录。二维码会定期自动刷新。')
        .fontSize(13)
        .fontColor(AuthUi.TEXT_SECONDARY)
        .lineHeight(18)
        .textAlign(TextAlign.Center)

      // QR 卡片：固定白底（二维码黑白对比度为扫描物理需求，不随主题）
      Column() {
        if (this.qrPixelMap !== null) {
          Image(this.qrPixelMap)
            .width(220)
            .height(220)
            .objectFit(ImageFit.Contain)
        } else {
          Column({ space: 8 }) {
            Text(this.errorText.length > 0 ? this.errorText : this.connectingLabel())
              .fontSize(13)
              .fontColor(this.errorText.length > 0 ? AuthUi.TEXT_ERROR : AuthUi.TEXT_SECONDARY)
              .textAlign(TextAlign.Center)
          }
          .width(220)
          .height(220)
          .justifyContent(FlexAlign.Center)
        }
      }
      .width(260)
      .padding(20)
      .borderRadius(12)
      .backgroundColor('#FFFFFF')

      Text('使用手机号登录')
        .fontSize(13)
        .fontColor(AuthUi.ACCENT)
        .onClick((): void => {
          // F39 P2：改路由跳转——冷启动 pending QR 恢复场景栈中无 LoginPage，
          // router.back() 会落 Index 未登录空态；pushUrl 在两种栈形态下均落登录页
          router.pushUrl({ url: 'pages/LoginPage' });
        })

      Text('代理设置')
        .fontSize(13)
        .fontColor(AuthUi.ACCENT)
        .onClick((): void => {
          router.pushUrl({ url: 'pages/ProxyPage' });
        })
    }
    .width('100%').constraintSize({ maxWidth: AuthUi.CARD_MAX_WIDTH })
    .padding(24)
    .justifyContent(FlexAlign.Center)
    .height('100%')
  }
}
