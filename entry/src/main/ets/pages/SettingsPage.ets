/**
 * 设置页（M6-8）：通知预览开关 / 代理设置入口 / 登出 / 关于（版本信息）。
 *
 * - 通知预览：ConfigStore.notify_preview 持久化，关闭后本地通知正文固定「你有一条新消息」
 *   （NotificationService 组装时分流），标题仍为会话名；
 * - 关于：应用版本（app.json5 versionName 硬编码镜像，与 AppScope 同步维护）+
 *   TDLib 版本（td_execute getOption(version) 同步探测，1.8.63 契约仅此两项可同步）；
 * - 登出：TDLib logOut → authorizationStateLoggingOut 流转，Index 观察者自动回登录页
 *   （二次确认 AlertDialog，防误触——比原 Index 菜单直出更稳）。
 */
import { router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ChatUi } from './ChatUi';
import { AuthService } from '../core/AuthService';
import { ConfigStore } from '../core/ConfigStore';
import { ThemeStore } from '../core/ThemeStore';
import { StaticMapProvider } from '../core/StaticMapProvider';
import { TdClient } from '../tdlib/TdClient';
import { TdReq, TdField, ErrorType } from '../core/TdConstants';
import { BackIcon } from '../components/Icons';
import { FileStats, StorageUsage } from '../core/FileStats';
import { common } from '@kit.AbilityKit';

/** 应用版本（与 AppScope/app.json5 versionName 同步维护） */
const APP_VERSION: string = '0.3.0';

@Entry
@Component
struct SettingsPage {
  /** F20：主题代次（ThemeStore.setMode 自增）；build 里按奇偶切换分支强制整页重挂载 */
  @StorageLink('uiThemeRev') themeRev: number = 0;

  @State notifyPreview: boolean = true;
  @State tdlibVersion: string = '';
  /** 高德静态地图 Key（F06：为空 = 位置气泡用灰底卡片） */
  @State mapKey: string = '';
  /** F20：浅色主题开关镜像（ThemeStore 为真源） */
  @State lightTheme: boolean = ThemeStore.getInstance().isLight();
  /** F21：存储占用（数据库 / 媒体 / 应用缓存） */
  @State usage: StorageUsage = new StorageUsage();
  @State usageLoading: boolean = true;
  @State clearing: boolean = false;

  aboutToAppear(): void {
    ConfigStore.getNotifyPreview()
      .then((enable: boolean): void => {
        this.notifyPreview = enable;
      })
      .catch((): void => {
      });
    ConfigStore.getMapKey()
      .then((key: string): void => {
        this.mapKey = key;
      })
      .catch((): void => {
      });
    this.probeTdlibVersion();
    this.refreshUsage();
  }

  /** F21：统计三个目录占用（同步递归，量级可控；放在 setTimeout 让页面先画出骨架） */
  private refreshUsage(): void {
    this.usageLoading = true;
    setTimeout((): void => {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const filesDir: string = ctx.filesDir;
      const next: StorageUsage = new StorageUsage();
      next.db = FileStats.measure(`${filesDir}/tdlib/db`);
      next.media = FileStats.measure(`${filesDir}/tdlib/files`);
      next.cache = FileStats.measure(ctx.cacheDir);
      this.usage = next;
      this.usageLoading = false;
    }, 30);
  }

  /** F21：清除可重新获取的缓存（媒体 + 应用缓存；不动数据库） */
  private clearCaches(): void {
    this.getUIContext().showAlertDialog({
      title: '清除缓存',
      message: '将删除已下载的媒体文件与应用临时缓存（消息数据库保留）。' +
        '清除后图片/视频会在打开时重新下载。',
      autoCancel: true,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '清除',
        fontColor: ChatUi.BUBBLE_ERROR,
        action: (): void => {
          this.clearing = true;
          const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
          const filesDir: string = ctx.filesDir;
          setTimeout((): void => {
            const media: number = FileStats.clear(`${filesDir}/tdlib/files`);
            const cache: number = FileStats.clear(ctx.cacheDir);
            this.clearing = false;
            this.refreshUsage();
            this.showToast(`已清除 ${media + cache} 个文件`);
          }, 30);
        }
      }
    });
  }

  private showToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (err) {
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
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          this.sectionAppearance()
          this.sectionLocation()
          this.sectionNetwork()
          this.sectionStorage()
          this.sectionAbout()
          this.sectionAccount()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 12, right: 12, bottom: 28 })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.CHAT_BG)
  }

  // ---------------- 通用骨架（分组标题 + 卡片 + 行） ----------------

  @Builder
  topBar() {
    Row({ space: 12 }) {
      BackIcon({ iconSize: 20, iconColor: ChatUi.TEXT_PRIMARY })
        .width(32)
        .height(32)
        .onClick((): void => {
          router.back();
        })
      Text('设置')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .layoutWeight(1)
    }
    .width('100%')
    .height(54)
    .padding({ left: 14, right: 16 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(ChatUi.LIST_BG)
  }

  /** 分组标题：统一 13 号次级色，左右 28（卡片左缘 12 + 卡内 16），上下 18/8 */
  @Builder
  sectionHeader(title: string) {
    Text(title)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(ChatUi.TEXT_SECONDARY)
      .width('100%')
      .padding({ left: 16, right: 16, top: 20, bottom: 8 })
  }

  /** 行分隔线：左缩进 16（卡内对齐文字左缘），不跨到卡片圆角外 */
  @Builder
  rowDivider() {
    Column() {
      Row()
        .width('100%')
        .height(0.5)
        .backgroundColor(ChatUi.DIVIDER)
    }
    .width('100%')
    .padding({ left: 16 })
  }

  /** 开关行：标题（+可选副标题）左，开关右且垂直居中 */
  @Builder
  toggleRow(title: string, subtitle: string, isOn: boolean, onChange: (value: boolean) => void) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(title)
          .fontSize(15)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .width('100%')
        if (subtitle.length > 0) {
          Text(subtitle)
            .fontSize(12)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .width('100%')
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: isOn })
        .selectedColor(ChatUi.ACCENT)
        .onChange((value: boolean): void => {
          onChange(value);
        })
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  /** 导航行：标题左、›右，可点 */
  @Builder
  navRow(title: string, onTap: () => void) {
    Row({ space: 12 }) {
      Text(title)
        .fontSize(15)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .layoutWeight(1)
      Text('›')
        .fontSize(18)
        .fontColor(ChatUi.TEXT_SECONDARY)
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      onTap();
    })
  }

  /** 键值行：标题左、值右（同一行基线对齐） */
  @Builder
  valueRow(title: string, value: string) {
    Row({ space: 12 }) {
      Text(title)
        .fontSize(15)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .layoutWeight(1)
      Text(value)
        .fontSize(13)
        .fontColor(ChatUi.TEXT_SECONDARY)
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  // ---------------- 分组 ----------------

  @Builder
  sectionAppearance() {
    this.sectionHeader('外观与通知')
    Column() {
      this.toggleRow('浅色主题', '关闭则使用深色（默认）', this.lightTheme, (isOn: boolean): void => {
        ThemeStore.getInstance().setMode(isOn ? 'light' : 'dark');
        this.lightTheme = isOn;
        // ArkUI V1：ChatUi.X 是普通 getter，不参与脏检查 → 重建由 ThemeStore.setMode 自增
        // uiThemeRev 驱动：各路由页 build 里的 themeRev 奇偶双分支整页重挂载，原地瞬时生效且栈保留
      })
      this.rowDivider()
      this.toggleRow('通知预览', '关闭后通知不显示消息内容', this.notifyPreview,
        (isOn: boolean): void => {
          this.notifyPreview = isOn;
          ConfigStore.putNotifyPreview(isOn).catch((): void => {
          });
        })
    }
    .width('100%')
    .backgroundColor(ChatUi.LIST_BG)
    .borderRadius(12)
    .clip(true)
  }

  @Builder
  sectionLocation() {
    this.sectionHeader('位置')
    Column() {
      Column({ space: 8 }) {
        Column({ space: 3 }) {
          Text('静态地图 Key（高德）')
            .fontSize(15)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .width('100%')
          Text('留空则位置消息显示灰底卡片；填写后按坐标显示静态地图')
            .fontSize(12)
            .fontColor(ChatUi.TEXT_SECONDARY)
            .width('100%')
        }
        .alignItems(HorizontalAlign.Start)

        Row({ space: 10 }) {
          TextInput({ text: this.mapKey, placeholder: '高德 Web 服务 Key' })
            .height(38)
            .fontSize(13)
            .layoutWeight(1)
            .backgroundColor(ChatUi.SEARCH_BG)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .placeholderColor(ChatUi.TEXT_SECONDARY)
            .borderRadius(8)
            .onChange((value: string): void => {
              this.mapKey = value;
            })
          Text('保存')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(ChatUi.ACCENT)
            .height(38)
            .padding({ left: 14, right: 14 })
            .borderRadius(8)
            .backgroundColor('#265288C1')
            .onClick((): void => {
              ConfigStore.putMapKey(this.mapKey).then((): void => {
                StaticMapProvider.invalidateKey();
                this.showToast(this.mapKey.trim().length > 0
                  ? '已保存，重新进入聊天生效' : '已清空，位置改用灰底卡片');
              }).catch((): void => {
              });
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    }
    .width('100%')
    .backgroundColor(ChatUi.LIST_BG)
    .borderRadius(12)
    .clip(true)
  }

  @Builder
  sectionNetwork() {
    this.sectionHeader('网络')
    Column() {
      this.navRow('代理设置', (): void => {
        router.pushUrl({ url: 'pages/ProxyPage' }).catch((): void => {
        });
      })
    }
    .width('100%')
    .backgroundColor(ChatUi.LIST_BG)
    .borderRadius(12)
    .clip(true)
  }

  @Builder
  sectionStorage() {
    this.sectionHeader('存储')
    Column() {
      Row({ space: 12 }) {
        Text('占用空间')
          .fontSize(15)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .layoutWeight(1)
        if (this.usageLoading) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(ChatUi.TEXT_SECONDARY)
        } else {
          Text(FileStats.format(this.usage.db.bytes + this.usage.media.bytes + this.usage.cache.bytes))
            .fontSize(13)
            .fontColor(ChatUi.TEXT_SECONDARY)
        }
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)

      if (!this.usageLoading) {
        this.rowDivider()
        this.usageRow('消息数据库', this.usage.db.files, this.usage.db.bytes)
        this.usageRow('媒体缓存', this.usage.media.files, this.usage.media.bytes)
        this.usageRow('应用缓存', this.usage.cache.files, this.usage.cache.bytes)
      }

      this.rowDivider()
      Row({ space: 10 }) {
        Text('重新统计')
          .fontSize(14)
          .fontColor(ChatUi.ACCENT)
          .height(36)
          .padding({ left: 14, right: 14 })
          .borderRadius(8)
          .onClick((): void => {
            this.refreshUsage();
          })
        Blank()
        Text(this.clearing ? '清除中…' : '清除缓存')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.clearing ? ChatUi.TEXT_SECONDARY : ChatUi.BUBBLE_ERROR)
          .height(36)
          .padding({ left: 14, right: 14 })
          .borderRadius(8)
          .backgroundColor('#2AEF5959')
          .enabled(!this.clearing)
          .onClick((): void => {
            if (this.clearing) {
              return;
            }
            this.clearCaches();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .backgroundColor(ChatUi.LIST_BG)
    .borderRadius(12)
    .clip(true)
  }

  /** 存储明细行：名称 + 文件数（左）／占用（右） */
  @Builder
  usageRow(title: string, files: number, bytes: number) {
    Row({ space: 12 }) {
      Text(`${title} · ${files} 个文件`)
        .fontSize(13)
        .fontColor(ChatUi.TEXT_SECONDARY)
        .layoutWeight(1)
      Text(FileStats.format(bytes))
        .fontSize(13)
        .fontColor(ChatUi.TEXT_SECONDARY)
    }
    .width('100%')
    .height(38)
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  sectionAbout() {
    this.sectionHeader('关于')
    Column() {
      this.valueRow('应用版本', APP_VERSION)
      this.rowDivider()
      this.valueRow('TDLib 版本', this.tdlibVersion.length > 0 ? this.tdlibVersion : '1.8.63')
    }
    .width('100%')
    .backgroundColor(ChatUi.LIST_BG)
    .borderRadius(12)
    .clip(true)
  }

  @Builder
  sectionAccount() {
    this.sectionHeader('账号')
    // 点击挂外层 wrapper（§十二坑2 处方：builder 深处 onClick 偶发不响应）
    Column() {
      Text('登出账号')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.BUBBLE_ERROR)
        .textAlign(TextAlign.Center)
        .width('100%')
        .height(46)
    }
    .width('100%')
    .borderRadius(12)
    .backgroundColor('#2EEF5959')
    .onClick((): void => {
      hilog.info(0x0012, 'SettingsPage', 'TODO-REMOVE-LOGOUT onClick fired');
      this.confirmLogout();
    })
  }

  /** 登出二次确认（AlertDialog）：logOut 触发授权状态机流转自动回登录页 */
  private confirmLogout(): void {
    hilog.info(0x0012, 'SettingsPage', 'TODO-REMOVE-LOGOUT confirmLogout entered');
    this.getUIContext().showAlertDialog({

      title: '登出账号',
      message: '确定退出当前账号？本地登录态将清除（消息数据库保留，重新登录后可继续查看）。',
      autoCancel: true,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '登出',
        fontColor: ChatUi.BUBBLE_ERROR,
        action: (): void => {
          AuthService.getInstance().logOut();
        }
      }
    });
    hilog.info(0x0012, 'SettingsPage', 'TODO-REMOVE-LOGOUT showAlertDialog called');
  }

  /** td_execute 同步探测 TDLib 版本（1.8.63 契约：getOption(version) 可同步调用） */
  private probeTdlibVersion(): void {
    try {
      const request: Record<string, Object> = { '@type': TdReq.GET_OPTION, 'name': 'version' };
      const response: Record<string, Object> = TdClient.getInstance().execute(request);
      const typeObj: Object | undefined = response[TdField.TYPE];
      if (typeObj === ErrorType.INVALID) {
        return;
      }
      const valueObj: Object | undefined = response[TdField.VALUE];
      if (typeof valueObj === 'string' && valueObj.length > 0) {
        this.tdlibVersion = valueObj;
      }
    } catch (err) {
      // 探测失败保持默认显示
    }
  }
}
