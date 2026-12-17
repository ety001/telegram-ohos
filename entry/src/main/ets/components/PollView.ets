/**
 * 投票气泡（F05）。
 *
 * 视觉口径：tdesktop 5.7.2 `history/view/media/history_view_poll.cpp`
 * + `ui/chat/chat.style` 的 `historyPoll*` 段（尺寸见 `docs/todo/F05-poll-messages.md` §0）。
 *
 * 结构（自上而下）：
 *   问题（15 semibold）
 *   副标题（13，类型 · 匿名/公开 · 已结束）
 *   选项 × N：左侧单选圆 18∅/2 描边 + 文本 + 右侧百分比；结果态在文本下方画 4vp 填充条
 *   底部：结果态「N 票」，可投且多选时「投票」按钮
 *
 * 交互：
 * - 单选可投：点选项立即提交（已选项再点=收回，提交空数组）
 * - 多选可投：本地累积，点底部「投票」一次性提交
 * - 已结束/已投票：不可点
 */
import { PollModel, PollOptionModel } from '../core/PollModel';
import { ChatUi } from '../pages/ChatUi';

/** 单选圆直径（官方 historyPollRadio.diameter 18px） */
const RADIO_SIZE: number = 18;
/** 单选圆描边（官方 thickness 2px） */
const RADIO_STROKE: number = 2;
/** 选项左内边距（官方 historyPollAnswerPadding.left 32px） */
const ANSWER_PADDING_LEFT: number = 32;
/** 选项上/下内边距（官方 10px） */
const ANSWER_PADDING_V: number = 10;
/** 填充条高度/圆角/距底/距右（官方 4 / 1 / 2 / 4） */
const BAR_HEIGHT: number = 4;
const BAR_RADIUS: number = 1;
const BAR_BOTTOM: number = 2;
const BAR_RIGHT: number = 4;

@Component
export struct PollView {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  /** @Prop：宿主（MessageBubble）随 keySuffix 重建本组件 */
  @Prop poll: PollModel = new PollModel();
  /** 气泡方向（出向配色微调） */
  @Prop isOutgoing: boolean = false;
  /** 投票提交回调（optionIds 为空 = 收回） */
  onVote: (optionIds: Array<number>) => void = (optionIds: Array<number>): void => {
  };

  /** 多选：本地待提交选中集 */
  @State pendingIds: Array<number> = [];

  private togglePending(index: number): void {
    const next: Array<number> = [];
    let has: boolean = false;
    for (const id of this.pendingIds) {
      if (id === index) {
        has = true;
      } else {
        next.push(id);
      }
    }
    if (!has) {
      next.push(index);
    }
    this.pendingIds = next;
  }

  private isPending(index: number): boolean {
    for (const id of this.pendingIds) {
      if (id === index) {
        return true;
      }
    }
    return false;
  }

  private onOptionTap(index: number): void {
    const poll: PollModel = this.poll;
    if (!poll.canVote()) {
      return;
    }
    if (poll.allowsMultiple) {
      this.togglePending(index);
      return;
    }
    // 单选：点击已选项 = 收回（官方同）
    if (poll.options[index].chosen) {
      this.onVote([]);
    } else {
      this.onVote([index]);
    }
  }

  private submitMultiple(): void {
    if (this.pendingIds.length === 0) {
      return;
    }
    this.onVote(this.pendingIds.slice());
    this.pendingIds = [];
  }

  private optionFilled(option: PollOptionModel, index: number): boolean {
    if (this.poll.showResults) {
      return option.chosen || option.correct;
    }
    return this.isPending(index) || option.chosen;
  }

  @Builder
  optionRow(option: PollOptionModel, index: number) {
    Column() {
      Row() {
        // 单选圆（结果态用实心点表示已选；多选/测验用勾叉由百分比区表达）
        Stack() {
          Circle()
            .width(RADIO_SIZE)
            .height(RADIO_SIZE)
            .fill(Color.Transparent)
            .stroke(this.optionSelected(option, index) ? ChatUi.ACCENT : ChatUi.ICON_FG)
            .strokeWidth(RADIO_STROKE)
          if (this.optionSelected(option, index)) {
            Circle()
              .width(RADIO_SIZE - RADIO_STROKE * 4)
              .height(RADIO_SIZE - RADIO_STROKE * 4)
              .fill(ChatUi.ACCENT)
          }
        }
        .width(RADIO_SIZE)
        .height(RADIO_SIZE)
        .margin({ left: 6.5 })

        Text(option.text)
          .fontSize(15)
          .lineHeight(20)
          .fontColor(ChatUi.TEXT_PRIMARY)
          .layoutWeight(1)
          .margin({ left: 6.5 })

        // 百分比 / 测验对错标记（仅结果态）
        if (this.poll.showResults) {
          if (option.correct) {
            Text('✓')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor('#5DC452')
              .margin({ left: 5 })
          } else if (option.wrong) {
            Text('✕')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(ChatUi.BUBBLE_ERROR)
              .margin({ left: 5 })
          }
          Text(option.percentText)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.optionSelected(option, index) ? ChatUi.TEXT_PRIMARY : ChatUi.DATE_TEXT_IN)
            .margin({ left: 5 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 填充条（结果态；按百分比画底色，官方 4vp 高、距右 4、距底 2）
      if (this.poll.showResults && this.optionFilled(option, index)) {
        Row() {
          Blank()
            .height(BAR_HEIGHT)
            .borderRadius(BAR_RADIUS)
            .backgroundColor(option.wrong ? ChatUi.BUBBLE_ERROR
              : (option.correct ? '#5DC452' : ChatUi.POLL_BAR))
            .width(`${option.percent > 0 ? option.percent : 4}%`)
          Blank().layoutWeight(1)
        }
        .width('100%')
        // 左缩进放 padding（margin 会叠加到 100% 宽度上，把条推出气泡右缘）
        .padding({ left: RADIO_SIZE + 13, right: BAR_RIGHT, top: 4, bottom: BAR_BOTTOM })
      }
    }
    .width('100%')
    .padding({ left: ANSWER_PADDING_LEFT, right: BAR_RIGHT, top: ANSWER_PADDING_V, bottom: ANSWER_PADDING_V })
    .alignItems(HorizontalAlign.Start)
    .onClick((): void => {
      this.onOptionTap(index);
    })
  }

  private optionSelected(option: PollOptionModel, index: number): boolean {
    if (this.poll.allowsMultiple && !this.poll.showResults) {
      return this.isPending(index) || option.chosen;
    }
    return option.chosen || this.isPending(index);
  }

  build() {
    Column() {
      // 问题
      Text(this.poll.question)
        .fontSize(15)
        .lineHeight(20)
        .fontWeight(FontWeight.Medium)
        .fontColor(ChatUi.TEXT_PRIMARY)
        .width('100%')
        .padding({ top: 7 })

      // 副标题（类型 · 匿名/公开 · 已结束）
      Text(this.poll.subtitle)
        .fontSize(13)
        .fontColor(this.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ top: 4 })

      // 选项列表
      Column() {
        ForEach(this.poll.options, (option: PollOptionModel, index: number): void => {
          this.optionRow(option, index)
        }, (option: PollOptionModel, index: number) => `${index}_${option.text}_${option.voterCount}_${option.chosen}`)
      }
      .width('100%')
      .padding({ top: 2 })

      // 测验解释（投票后显示）
      if (this.poll.showResults && this.poll.explanation.length > 0) {
        Text(this.poll.explanation)
          .fontSize(13)
          .fontColor(this.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
          .width('100%')
          .padding({ top: 4 })
      }

      // 底部（官方 paintBottom）：
      // - inlineFooter（单选匿名且非多选）→ 左对齐票数，无按钮
      // - 其余：票数左对齐；否则居中链接——结果态「查看结果」，多选态「投票」（未选时灰）
      if (this.poll.footerText().length > 0) {
        Text(this.poll.footerText())
          .fontSize(13)
          .fontColor(this.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
          .width('100%')
          .padding({ top: 5 })
      } else if (this.poll.showResults) {
        Text('查看结果')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 9 })
      } else if (this.poll.allowsMultiple) {
        Text('投票')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pendingIds.length > 0 ? ChatUi.ACCENT
            : (this.isOutgoing ? ChatUi.DATE_TEXT_OUT : ChatUi.DATE_TEXT_IN))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 9 })
          .onClick((): void => {
            this.submitMultiple();
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
