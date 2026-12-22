/**
 * 论坛话题列表页（F19，sm 断点栈页 + forum 群统一入口）：
 * 顶栏返回 + 群名，内容为 ForumTopicsPanel。点击话题推 ChatPage（threadId 过滤消息流）。
 */
import { router } from '@kit.ArkUI';
import { ChatListStore } from '../core/ChatListStore';
import { ForumTopicsPanel } from '../components/ForumTopicsPanel';
import { ChatUi } from './ChatUi';
import { BackIcon } from '../components/Icons';

@Entry
@Component
struct ForumPage {
  /** F20：主题代次（ThemeStore.setMode 自增）；build 里按奇偶切换分支强制整页重挂载 */
  @StorageLink('uiThemeRev') themeRev: number = 0;

  @State chatId: number = 0;
  @State chatTitle: string = '';

  aboutToAppear(): void {
    const params: Record<string, Object> | undefined =
      router.getParams() as Record<string, Object> | undefined;
    if (params !== undefined && params !== null) {
      const idObj: Object | undefined = params['chatId'];
      if (typeof idObj === 'number') {
        this.chatId = idObj;
      }
    }
    this.chatTitle = ChatListStore.getInstance().getTitle(this.chatId);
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
      // 顶部栏与 ChatPage 同规格：返回 + 群名（54 高 / padding 14,16 / 标题 15 Medium）
      Row({ space: 12 }) {
        BackIcon({ iconSize: 20, iconColor: ChatUi.TEXT_PRIMARY })
          .width(32)
          .height(32)
          .onClick((): void => {
            router.back();
          })
        Text(this.chatTitle)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .height(54)
      .padding({ left: 14, right: 16 })

      ForumTopicsPanel({ chatId: this.chatId })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ChatUi.LIST_BG)
  }
}

