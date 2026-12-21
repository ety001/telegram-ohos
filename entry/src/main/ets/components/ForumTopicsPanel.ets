/**
 * 论坛话题列表面板（F19）：forum 群打开时的话题列表。
 * tdesktop 里 Data::ForumTopic 就是 Dialogs::Entry——话题行 = 会话列表行骨架
 * （defaultDialogRow：行高 62 / 图标槽 46 / 文字列起点 68 / 未读徽标同款），
 * 差异仅在 46 槽内画话题色圆而非头像。点击推 ChatPage（带 threadId）。
 */
import { router } from '@kit.ArkUI';
import { TopicListStore, TopicRow } from '../core/TopicListStore';
import { ChatListObserver } from '../core/ChatListStore';
import { ChatUi, ChatMetrics } from '../pages/ChatUi';
import { CustomEmojiStore } from '../core/CustomEmojiStore';
import { SymbolIcon } from './Icons';

@Component
export struct ForumTopicsPanel {
  @Prop chatId: number = 0;
  /** md/lg 右栏内嵌时由宿主接管话题点击（不传则 sm 页面内 router 推 ChatPage） */
  onTopicSelected?: (topicId: number) => void;
  @State topics: Array<TopicRow> = [];
  /** 自定义 emoji 图就绪版本号（CustomEmojiStore 回调后重建行） */
  @State emojiTick: number = 0;
  private readonly storeObserver: ChatListObserver = (): void => {
    this.topics = TopicListStore.getInstance().getTopics();
    this.ensureTopicEmoji();
  };
  private readonly emojiObserver: () => void = (): void => {
    this.emojiTick += 1;
  };

  aboutToAppear(): void {
    TopicListStore.getInstance().start();
    TopicListStore.getInstance().addObserver(this.storeObserver);
    CustomEmojiStore.getInstance().addObserver(this.emojiObserver);
    this.topics = TopicListStore.getInstance().getTopics();
    this.ensureTopicEmoji();
    TopicListStore.getInstance().activate(this.chatId);
  }

  aboutToDisappear(): void {
    TopicListStore.getInstance().removeObserver(this.storeObserver);
    CustomEmojiStore.getInstance().removeObserver(this.emojiObserver);
  }

  /** 话题 emoji 图标 URI（读 emojiTick 建立 build 依赖：图就绪后整行重绘） */
  private topicEmojiUri(row: TopicRow): string {
    if (this.emojiTick < 0) {
      return '';
    }
    return CustomEmojiStore.getInstance().imageUri(row.emojiId);
  }

  /** 拉话题自定义 emoji 图标（缺图合并一次请求；就绪后 observer 触发重绘） */
  private ensureTopicEmoji(): void {
    const ids: Array<number> = [];
    for (const t of this.topics) {
      if (t.emojiId !== 0) {
        ids.push(t.emojiId);
      }
    }
    if (ids.length > 0) {
      CustomEmojiStore.getInstance().ensure(ids);
    }
  }

  build() {
    Column() {
      if (this.topics.length === 0) {
        Column() {
          Text('加载中…')
            .fontSize(ChatMetrics.ROW_SUBTITLE_FONT)
            .fontColor(ChatUi.TEXT_SECONDARY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 0 }) {
          ForEach(this.topics, (row: TopicRow) => {
            ListItem() {
              this.topicRow(row)
            }
          }, (row: TopicRow): string => `${row.topicId}_${row.preview.length}_${row.unreadCount}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.None)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  topicRow(row: TopicRow) {
    Row() {
      // 图标槽 = photoSize 46：话题色圆；有自定义 emoji 画 emoji，General 画喇叭，
      // 其余保持纯色圆（tdesktop：General 使用喇叭/公告图标语义）
      Stack({ alignContent: Alignment.Center }) {
        Circle()
          .width(ChatMetrics.ROW_AVATAR)
          .height(ChatMetrics.ROW_AVATAR)
          .fill(row.iconColor)
        if (this.topicEmojiUri(row).length > 0) {
          Image(this.topicEmojiUri(row))
            .width(ChatMetrics.ROW_AVATAR * 0.66)
            .height(ChatMetrics.ROW_AVATAR * 0.66)
        } else if (row.isGeneral) {
          SymbolIcon({ symbol: $r('sys.symbol.horn_fill'), iconSize: 20, iconColor: '#FFFFFF' })
        }
      }
      .width(ChatMetrics.ROW_AVATAR)
      .height(ChatMetrics.ROW_AVATAR)
      .margin({ top: ChatMetrics.ROW_AVATAR_TOP })

      Column() {
        Row() {
          Text(row.isGeneral ? row.name : `# ${row.name}`)
            .fontSize(ChatMetrics.ROW_TITLE_FONT)
            .fontWeight(FontWeight.Medium)
            .fontColor(ChatUi.TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(row.timeText)
            .fontSize(ChatMetrics.ROW_TIME_FONT)
            .fontColor(ChatUi.LIST_TIME)
            .margin({ left: 8 })
        }
        .width('100%')
        .height(ChatMetrics.ROW_NAME_HEIGHT)
        .alignItems(VerticalAlign.Center)

        Row() {
          Text(row.preview)
            .fontSize(ChatMetrics.ROW_SUBTITLE_FONT)
            .fontColor(ChatUi.LIST_PREVIEW)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (row.unreadCount > 0) {
            Text(`${row.unreadCount}`)
              .fontSize(ChatMetrics.BADGE_FONT)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .constraintSize({ minWidth: ChatMetrics.BADGE_MIN_WIDTH })
              .height(ChatMetrics.BADGE_HEIGHT)
              .borderRadius(ChatMetrics.BADGE_RADIUS)
              .textAlign(TextAlign.Center)
              .padding({ left: ChatMetrics.BADGE_PAD_H, right: ChatMetrics.BADGE_PAD_H })
              .backgroundColor(ChatUi.BADGE_BG)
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
    .padding({ left: ChatMetrics.ROW_PAD_H, right: ChatMetrics.ROW_PAD_H })
    .alignItems(VerticalAlign.Top)
    .onClick((): void => {
      if (this.onTopicSelected !== undefined) {
        this.onTopicSelected(row.topicId);
        return;
      }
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
}
