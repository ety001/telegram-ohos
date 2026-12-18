/**
 * 论坛话题列表页（F19，sm 断点栈页 + forum 群统一入口）：
 * 顶栏返回 + 群名，内容为 ForumTopicsPanel。点击话题推 ChatPage（threadId 过滤消息流）。
 */
import { router } from '@kit.ArkUI';
import { ChatListStore } from '../core/ChatListStore';
import { ForumTopicsPanel } from '../components/ForumTopicsPanel';

@Entry
@Component
struct ForumPage {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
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
      Row({ space: 8 }) {
        Text('‹')
          .fontSize(24)
          .fontColor($r('sys.color.font_primary'))
          .onClick((): void => {
            router.back();
          })
          .padding({ left: 12, right: 4 })
        Text(this.chatTitle)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('话题')
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ right: 16 })
      }
      .width('100%')
      .height(52)

      ForumTopicsPanel({ chatId: this.chatId })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.background_primary'))
  }
}

