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
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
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
      // 顶栏：返回 + 标题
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
      }
      .width('100%')
      .height(54)
      .padding({ left: 14, right: 16 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(ChatUi.LIST_BG)

      List({ space: 0 }) {
        // 外观（F20）：浅色主题
        ListItem() {
          Row({ space: 12 }) {
            Column({ space: 2 }) {
              Text('浅色主题')
                .fontSize(15)
                .fontColor(ChatUi.TEXT_PRIMARY)
              Text('关闭则使用深色（默认）')
                .fontSize(12)
                .fontColor(ChatUi.TEXT_SECONDARY)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: ThemeStore.getInstance().isLight() })
              .onChange((isOn: boolean): void => {
                ThemeStore.getInstance().setMode(isOn ? 'light' : 'dark');
                this.lightTheme = isOn;
                // ArkUI V1：无状态依赖的属性表达式只求值一次（`ChatUi.X` 是普通 getter，
                // 不参与脏检查），改主题后已建节点不会重取色 —— 只能重建页面树。
                // 做法：清栈回到会话列表（冷建），配色随即整体生效。
                try {
                  this.getUIContext().getRouter().clear();
                  this.getUIContext().getRouter().replaceUrl({ url: 'pages/Index' });
                } catch (err) {
                }
              })
          }
          .width('100%')
          .padding({ left: 14, right: 16, top: 10, bottom: 10 })
          .alignItems(VerticalAlign.Center)
        }
        .backgroundColor(ChatUi.LIST_BG)

        // 通知预览
        ListItem() {
          Row({ space: 12 }) {
            Column({ space: 2 }) {
              Text('通知预览')
                .fontSize(15)
                .fontColor(ChatUi.TEXT_PRIMARY)
              Text('关闭后通知不显示消息内容')
                .fontSize(12)
                .fontColor(ChatUi.TEXT_SECONDARY)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.notifyPreview })
              .onChange((isOn: boolean): void => {
                this.notifyPreview = isOn;
                ConfigStore.putNotifyPreview(isOn).catch((): void => {
                });
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
          .alignItems(VerticalAlign.Center)
        }

        // 静态地图 Key（F06 增强）：Key 即开关——空 = 灰底卡片，填了才拉高德静态图
        ListItem() {
          Column({ space: 6 }) {
            Text('静态地图 Key（高德）')
              .fontSize(15)
              .fontColor(ChatUi.TEXT_PRIMARY)
            Text('留空则位置消息显示灰底卡片；填写后按坐标显示静态地图')
              .fontSize(12)
              .fontColor(ChatUi.TEXT_SECONDARY)
            TextInput({ text: this.mapKey, placeholder: '高德 Web 服务 Key' })
              .height(40)
              .fontSize(13)
              .backgroundColor(ChatUi.SEARCH_BG)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .placeholderColor(ChatUi.TEXT_SECONDARY)
              .borderRadius(8)
              .onChange((value: string): void => {
                this.mapKey = value;
              })
            Row() {
              Blank()
              Text('保存')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(ChatUi.ACCENT)
                .onClick((): void => {
                  ConfigStore.putMapKey(this.mapKey).then((): void => {
                    StaticMapProvider.invalidateKey();
                    this.getUIContext().getPromptAction().showToast({
                      message: this.mapKey.trim().length > 0 ? '已保存，重新进入聊天生效' : '已清空，位置改用灰底卡片',
                      duration: 2000
                    });
                  }).catch((): void => {
                  });
                })
            }
            .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        }

        // 代理设置入口
        ListItem() {
          Row() {
            Text('代理设置')
              .fontSize(15)
              .fontColor(ChatUi.TEXT_PRIMARY)
              .layoutWeight(1)
            Text('>')
              .fontSize(16)
              .fontColor(ChatUi.TEXT_SECONDARY)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .alignItems(VerticalAlign.Center)
          .onClick((): void => {
            router.pushUrl({ url: 'pages/ProxyPage' }).catch((): void => {
            });
          })
        }

        // 存储占用与清理（F21）
        ListItem() {
          Column({ space: 8 }) {
            Row() {
              Text('存储占用')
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
            if (!this.usageLoading) {
              Row() {
                Text(`消息数据库 · ${this.usage.db.files} 个文件`)
                  .fontSize(12)
                  .fontColor(ChatUi.TEXT_SECONDARY)
                  .layoutWeight(1)
                Text(FileStats.format(this.usage.db.bytes))
                  .fontSize(12)
                  .fontColor(ChatUi.TEXT_SECONDARY)
              }
              .width('100%')
              Row() {
                Text(`媒体缓存 · ${this.usage.media.files} 个文件`)
                  .fontSize(12)
                  .fontColor(ChatUi.TEXT_SECONDARY)
                  .layoutWeight(1)
                Text(FileStats.format(this.usage.media.bytes))
                  .fontSize(12)
                  .fontColor(ChatUi.TEXT_SECONDARY)
              }
              .width('100%')
              Row() {
                Text(`应用缓存 · ${this.usage.cache.files} 个文件`)
                  .fontSize(12)
                  .fontColor(ChatUi.TEXT_SECONDARY)
                  .layoutWeight(1)
                Text(FileStats.format(this.usage.cache.bytes))
                  .fontSize(12)
                  .fontColor(ChatUi.TEXT_SECONDARY)
              }
              .width('100%')
            }
            Row() {
              Text(this.clearing ? '清除中…' : '清除缓存')
                .fontSize(14)
                .fontColor(this.clearing ? ChatUi.TEXT_SECONDARY : ChatUi.BUBBLE_ERROR)
                .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                .borderRadius(16)
                .backgroundColor(ChatUi.SEARCH_BG)
                .enabled(!this.clearing)
                .onClick((): void => {
                  if (this.clearing) {
                    return;
                  }
                  this.clearCaches();
                })
              Blank()
              Text('重新统计')
                .fontSize(13)
                .fontColor(ChatUi.ACCENT)
                .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                .onClick((): void => {
                  this.refreshUsage();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        }

        // 登出
        ListItem() {
          Row() {
            Text('登出账号')
              .fontSize(15)
              .fontColor(ChatUi.BUBBLE_ERROR)
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .alignItems(VerticalAlign.Center)
          .onClick((): void => {
            this.confirmLogout();
          })
        }

        // 关于
        ListItem() {
          Column({ space: 6 }) {
            Row() {
              Text('应用版本')
                .fontSize(15)
                .fontColor(ChatUi.TEXT_PRIMARY)
                .layoutWeight(1)
              Text(APP_VERSION)
                .fontSize(13)
                .fontColor(ChatUi.TEXT_SECONDARY)
            }
            .width('100%')
            Row() {
              Text('TDLib 版本')
                .fontSize(15)
                .fontColor(ChatUi.TEXT_PRIMARY)
                .layoutWeight(1)
              Text(this.tdlibVersion.length > 0 ? this.tdlibVersion : '1.8.63')
                .fontSize(13)
                .fontColor(ChatUi.TEXT_SECONDARY)
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(ChatUi.CHAT_BG)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.CHAT_BG)
  }

  /** 登出二次确认（AlertDialog）：logOut 触发授权状态机流转自动回登录页 */
  private confirmLogout(): void {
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
