/**
 * F12 内联键盘模型：message.reply_markup → 行／按钮投影。
 *
 * 1.8.63 实测结构（`strings libtdjson.so` 确认类名）：
 *   replyMarkupInlineKeyboard { rows: vector<vector<inlineKeyboardButton>> }
 *   inlineKeyboardButton { text, type }
 *   type = inlineKeyboardButtonTypeCallback { data: bytes(base64) }
 *        | inlineKeyboardButtonTypeUrl { url }
 *        | inlineKeyboardButtonTypeCopyText { text }
 *        | 其它（switchInline / loginUrl / webApp / buy / user / game）→ 本版按"暂不支持"
 *
 * 约束：callback 的 data 是 bytes──JSON 里就是 base64 字符串，必须**原样回传**
 * （decode 再 encode 会破坏二进制 payload，机器人侧校验必失败）。
 */
import { TdField } from './TdConstants';

/** 按钮动作类型 */
export class BotButtonKind {
  static readonly CALLBACK: string = 'callback';
  static readonly URL: string = 'url';
  static readonly COPY: string = 'copy';
  static readonly OTHER: string = 'other';
}

export class BotButton {
  text: string = '';
  kind: string = BotButtonKind.OTHER;
  /** callback: base64 data；url: 链接；copy: 待复制文本 */
  payload: string = '';
}

/** getCallbackQueryAnswer 应答（F12）：text 展示为 toast/对话框，url 非空则打开链接 */
export class CallbackAnswer {
  text: string = '';
  url: string = '';
  showAlert: boolean = false;
}

export class InlineKeyboardModel {
  rows: Array<Array<BotButton>> = [];

  /** 官方上限：一行最多 8 个按钮（超出按 8 列换行由服务端决定，这里做防御性截断） */
  static readonly MAX_COLS: number = 8;

  static of(message: Record<string, Object>): InlineKeyboardModel | null {
    const markup: Record<string, Object> | null = InlineKeyboardModel.asRecord(message[TdField.REPLY_MARKUP]);
    if (markup === null) {
      return null;
    }
    if (markup[TdField.TYPE] !== 'replyMarkupInlineKeyboard') {
      return null; // replyMarkupShowKeyboard / ForceReply / RemoveKeyboard：本版不渲染
    }
    const rowsObj: Object | undefined = markup['rows'];
    if (!Array.isArray(rowsObj)) {
      return null;
    }
    const model: InlineKeyboardModel = new InlineKeyboardModel();
    const rows: Array<Object> = rowsObj as Array<Object>;
    for (let i = 0; i < rows.length; i++) {
      const rowObj: Object = rows[i];
      if (!Array.isArray(rowObj)) {
        continue;
      }
      const cells: Array<Object> = rowObj as Array<Object>;
      const line: Array<BotButton> = [];
      for (let j = 0; j < cells.length && line.length < InlineKeyboardModel.MAX_COLS; j++) {
        const btn: BotButton | null = InlineKeyboardModel.parseButton(InlineKeyboardModel.asRecord(cells[j]));
        if (btn !== null) {
          line.push(btn);
        }
      }
      if (line.length > 0) {
        model.rows.push(line);
      }
    }
    return model.rows.length > 0 ? model : null;
  }

  private static parseButton(raw: Record<string, Object> | null): BotButton | null {
    if (raw === null) {
      return null;
    }
    const textObj: Object | undefined = raw['text'];
    const text: string = typeof textObj === 'string' ? textObj : '';
    if (text.length === 0) {
      return null;
    }
    const btn: BotButton = new BotButton();
    btn.text = text;
    // 注意：按钮的动作对象在 **'type' 键**下（raw['@type'] 是按钮类名 'inlineKeyboardButton'，
    // 早期写成 raw[TdField.TYPE] 会让所有按钮都判成"暂不支持"，实测 toast 才暴露）
    const type: Record<string, Object> | null = InlineKeyboardModel.asRecord(raw['type']);
    const typeName: string = type === null ? '' : InlineKeyboardModel.str(type, TdField.TYPE);
    if (typeName === 'inlineKeyboardButtonTypeCallback') {
      btn.kind = BotButtonKind.CALLBACK;
      btn.payload = InlineKeyboardModel.str(type, 'data');
    } else if (typeName === 'inlineKeyboardButtonTypeUrl') {
      btn.kind = BotButtonKind.URL;
      btn.payload = InlineKeyboardModel.str(type, 'url');
    } else if (typeName === 'inlineKeyboardButtonTypeCopyText') {
      btn.kind = BotButtonKind.COPY;
      btn.payload = InlineKeyboardModel.str(type, 'text');
    } else {
      btn.kind = BotButtonKind.OTHER; // switchInline / loginUrl / webApp / buy / user / game
    }
    return btn;
  }

  /** 是否所有按钮都只有文本（用于「暂不支持」提示文案） */
  unsupportedCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.rows.length; i++) {
      const line: Array<BotButton> = this.rows[i];
      for (let j = 0; j < line.length; j++) {
        if (line[j].kind === BotButtonKind.OTHER) {
          n += 1;
        }
      }
    }
    return n;
  }

  private static str(rec: Record<string, Object> | null, key: string): string {
    if (rec === null) {
      return '';
    }
    const v: Object | undefined = rec[key];
    return typeof v === 'string' ? v : '';
  }

  private static asRecord(value: Object | undefined): Record<string, Object> | null {
    if (value === undefined || value === null || typeof value !== 'object') {
      return null;
    }
    return value as Record<string, Object>;
  }
}
