/**
 * 论坛话题列表面板（F19）：forum 群打开时替代消息流展示。
 * 行 = 色块圆点 + 话题名 + 未读徽标；点击推 ChatPage（带 threadId）。
 * 视觉基调参照 tdesktop：General 话题名不带 # 前缀，其余话题官方渲染为「# 话题名」。
 */
import { router } from '@kit.ArkUI';
import { TopicListStore, TopicRow } from '../core/TopicListStore';
import { ChatListObserver } from '../core/ChatListStore';

@Component
export struct ForumTopicsPanel {
  @Prop chatId: number = 0;
  @State topics: Array<TopicRow> = [];
  private readonly storeObserver: ChatListObserver = (): void => {
    this.topics = TopicListStore.getInstance().getTopics();
  };

  aboutToAppear(): void {
    TopicListStore.getInstance().start();
    TopicListStore.getInstance().addObserver(this.storeObserver);
    this.topics = TopicListStore.getInstance().getTopics();
    TopicListStore.getInstance().activate(this.chatId);
  }

  aboutToDisappear(): void {
    TopicListStore.getInstance().removeObserver(this.storeObserver);
  }

  build() {
    Column() {
      if (this.topics.length === 0) {
        Column() {
          Text('加载中…')
            .fontSize(14)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 0 }) {
          ForEach(this.topics, (row: TopicRow) => {
            ListItem() {
              Row({ space: 12 }) {
                Circle()
                  .width(26)
                  .height(26)
                  .fill(row.iconColor)
                Text(row.isGeneral ? row.name : `# ${row.name}`)
                  .fontSize(16)
                  .fontWeight(row.isGeneral ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor($r('sys.color.font_primary'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (row.unreadCount > 0) {
                  Text(`${row.unreadCount}`)
                    .fontSize(12)
                    .fontColor('#FFFFFF')
                    .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                    .borderRadius(12)
                    .backgroundColor('#2AEF5959')
                }
              }
              .width('100%')
              .height(56)
              .padding({ left: 16, right: 16 })
              .onClick((): void => {
                const params: Record<string, Object> = {
                  'chatId': this.chatId,
                  'threadId': row.topicId
                };
                router.pushUrl({ url: 'pages/ChatPage', params: params })
                  .catch((err: Error): void => {
                    console.error(`route to topic failed: ${err.message}`);
                  });
              })
            }
          }, (row: TopicRow): string => `${row.topicId}`)
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
  }
}
