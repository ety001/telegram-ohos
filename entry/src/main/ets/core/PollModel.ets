/**
 * 投票消息模型（F05）。
 *
 * 数据源：`messagePoll.poll`（TDLib 1.8.63 schema）
 *   poll {
 *     id:int64, question:string, options:Array<pollOption>, total_voter_count:int32,
 *     recent_voter_ids, is_anonymous, type:{@type:pollTypeRegular|pollTypeQuiz, correct_option_id},
 *     open_period, close_date, is_closed
 *   }
 *   pollOption { text:string, voter_count:int32, is_chosen:bool, is_being_chosen:bool }
 *
 * 显示口径对齐 tdesktop 5.7.2 `history/view/media/history_view_poll.cpp`：
 * - 结果展示（百分比 + 填充条）门控：已投票 或 已结束（`showVotes()`）
 * - 百分比取整用「最大余数法」（官方 `CountNicePercent` / `AdjustPercentCount`），合计恒 100%
 * - 测验：正确项标绿 ✓，自己误选标红 ✕
 */
/** 单个选项的展示状态 */
export class PollOptionModel {
  text: string = '';
  voterCount: number = 0;
  chosen: boolean = false;
  beingChosen: boolean = false;
  /** 百分比（整数，已按最大余数法配平；结果态才有意义） */
  percent: number = 0;
  /** 百分比文本（`48%`） */
  percentText: string = '';
  /** 测验：该项是正确答案 */
  correct: boolean = false;
  /** 测验：自己选了但选错 */
  wrong: boolean = false;
}

/** 投票气泡模型 */
export class PollModel {
  /**
   * TDLib poll.id 原始值（1.8.63 tdjson 把超大 int64 输出为字符串，如 "1234567890123456789"）。
   * 必须原样回传：转 number 会丢精度（>2^53），setPollAnswer 会指向错误的 poll。
   */
  pollId: string = '';
  question: string = '';
  options: Array<PollOptionModel> = [];
  totalVoters: number = 0;
  isClosed: boolean = false;
  isAnonymous: boolean = true;
  isQuiz: boolean = false;
  allowsMultiple: boolean = false;
  /** 允许改票/收回（1.8.63 poll.allows_revoting） */
  allowsRevoting: boolean = false;
  /** 正确答案下标（非测验为 -1） */
  correctIndex: number = -1;
  /** 测验解释文本（可为空） */
  explanation: string = '';
  /** 是否显示结果（已投票 或 已结束） */
  showResults: boolean = false;
  /** 是否自己已投票 */
  voted: boolean = false;
  /** 副标题：类型 · 可见性 [· 已结束] */
  subtitle: string = '';
  /** 自己已选中的选项下标集合（多选提交与「收回」用） */
  selectedIds(): Array<number> {
    const ids: Array<number> = [];
    for (let i = 0; i < this.options.length; i++) {
      if (this.options[i].chosen) {
        ids.push(i);
      }
    }
    return ids;
  }

  /** 是否允许点击选项：未结束，且（多选 / 未投票 / 允许改票） */
  canVote(): boolean {
    if (this.isClosed) {
      return false;
    }
    if (this.allowsMultiple) {
      return true;
    }
    return !this.voted || this.allowsRevoting;
  }

  /** 底部左侧票数文案（官方 _totalVotesLabel：0 票时为空、不绘制） */
  footerText(): string {
    return this.totalVoters > 0 ? `${this.totalVoters} 票` : '';
  }
}

/** 解析完成后统一派生：百分比 + 副标题（MessageContent.pollOf 末尾调用） */
export function finalizePoll(model: PollModel): PollModel {
  let voted: boolean = false;
  for (let i = 0; i < model.options.length; i++) {
    if (model.options[i].chosen) {
      voted = true;
      break;
    }
  }
  model.voted = voted;
  model.showResults = voted || model.isClosed;
  buildPercents(model);
  model.subtitle = buildSubtitle(model);
  return model;
}

/** 最大余数法配平百分比（官方 CountNicePercent 思路：先取整，再按余数补差） */
function buildPercents(model: PollModel): void {
  const options: Array<PollOptionModel> = model.options;
  if (!model.showResults || model.totalVoters <= 0 || options.length === 0) {
    for (const option of options) {
      option.percent = 0;
      option.percentText = '';
    }
    return;
  }
  const exact: Array<number> = [];
  const floors: Array<number> = [];
  let floorSum: number = 0;
  for (const option of options) {
    const value: number = option.voterCount * 100 / model.totalVoters;
    exact.push(value);
    const floor: number = Math.floor(value);
    floors.push(floor);
    floorSum += floor;
  }
  let left: number = 100 - floorSum;
  const percent: Array<number> = floors.slice();
  // 按小数部分从大到小补 1（left 可能为 0/1/2）
  while (left > 0) {
    let best: number = -1;
    let bestRemainder: number = -1;
    for (let i = 0; i < exact.length; i++) {
      const remainder: number = exact[i] - Math.floor(exact[i]);
      if (remainder > bestRemainder) {
        bestRemainder = remainder;
        best = i;
      }
    }
    if (best < 0) {
      break;
    }
    percent[best] = percent[best] + 1;
    exact[best] = exact[best] - (exact[best] - Math.floor(exact[best])); // 已补过，余数置 0
    left--;
  }
  for (let i = 0; i < options.length; i++) {
    options[i].percent = percent[i];
    options[i].percentText = `${percent[i]}%`;
    options[i].correct = model.isQuiz && i === model.correctIndex;
    options[i].wrong = model.isQuiz && options[i].chosen
      && model.correctIndex >= 0 && i !== model.correctIndex;
  }
}

/**
 * 副标题：官方只给一句定性文案（不含票数/多选）——
 * 已结束 →「投票已结束」；测验 →「匿名测验 / 公开测验」；投票 →「匿名投票 / 公开投票」。
 */
function buildSubtitle(model: PollModel): string {
  if (model.isClosed) {
    return '投票已结束';
  }
  if (model.isQuiz) {
    return model.isAnonymous ? '匿名测验' : '公开测验';
  }
  return model.isAnonymous ? '匿名投票' : '公开投票';
}
