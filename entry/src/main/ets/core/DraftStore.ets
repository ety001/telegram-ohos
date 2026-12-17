/**
 * 本地草稿仓库（M6-1）。单例。内存态。
 *
 * 背景（1.8.63 schema 审计结论，见 tmp/telegram-ohos-m6-gap-plan.md §4.1）：
 * TDLib 1.8.63 无 saveDraft/clearDraft 公开函数（上游已移除），客户端无法写云端草稿；
 * 云端草稿只能读（updateChatDraftMessage / chat.draft_message）与清（发送时
 * inputMessageText.clear_draft=true）。本地切换会话的输入内容因此由本仓库内存保存：
 * - ChatPanel 切会话（switchChat）/组件销毁时保存旧会话输入文本；
 * - 激活会话时恢复到输入框；发送成功即清除；
 * - 登出（reset）全清。
 *
 * 持久化（F22）：落到沙盒 filesDir/drafts.json（整份 JSON 快照，同步小 I/O）。
 * - `init(context)` 由 EntryAbility.onCreate 调用（与会话列表行渲染同序，避免首帧拿不到草稿）；
 * - 每次 save/clear/reset 同步重写整份文件（草稿只在切会话/发送时变，写入频率低）；
 * - **为什么不用 preferences**：实测 preferences.put/flush 的 Promise 在此设备上不 resolve（
 *   落盘文件始终只有 '{}'），改文件 I/O 后行为确定可验证。
 * 会话列表行显示优先级：本地草稿（红「草稿」）> 云端草稿（灰「草稿」）> last_message 预览
 * （云端草稿读取在 ChatUi.buildRow，本仓库只管本地侧）。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Context } from '@kit.AbilityKit';

const TAG: string = 'DraftStore';
const LOG_DOMAIN: number = 0x0012;
/** 草稿文件名（沙盒 filesDir 下；整份 JSON 快照，读写都是同步小 I/O） */
const DRAFT_FILE: string = 'drafts.json';

export type DraftObserver = () => void;

export class DraftStore {
  private static instance: DraftStore | null = null;

  private drafts: Map<number, string> = new Map();
  private observers: Array<DraftObserver> = [];
  /** 草稿文件绝对路径（init 后可用；空串 = 未初始化，退化为纯内存） */
  private filePath: string = '';
  private initStarted: boolean = false;

  private constructor() {
  }

  static getInstance(): DraftStore {
    if (DraftStore.instance === null) {
      DraftStore.instance = new DraftStore();
    }
    return DraftStore.instance;
  }

  /**
   * 初始化持久化（F22）：EntryAbility.onCreate 调一次；幂等。
   * 读到快照后回填内存并通知一次（会话列表据此刷新「草稿」标记）。
   */
  init(context: Context): void {
    if (this.initStarted) {
      return;
    }
    this.initStarted = true;
    this.filePath = `${context.filesDir}/${DRAFT_FILE}`;
    const raw: string = this.readFile();
    if (raw.length === 0) {
      return;
    }
    this.loadFromJson(raw);
    this.notifyChanged();
  }

  /** 读整份草稿快照（文件不存在/读失败 → 空串，不影响启动） */
  private readFile(): string {
    if (this.filePath.length === 0) {
      return '';
    }
    let file: fileIo.File | null = null;
    try {
      const stat: fileIo.Stat = fileIo.statSync(this.filePath);
      if (stat.size <= 0) {
        return '';
      }
      file = fileIo.openSync(this.filePath, fileIo.OpenMode.READ_ONLY);
      const buf: ArrayBuffer = new ArrayBuffer(stat.size);
      const readLen: number = fileIo.readSync(file.fd, buf);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
      const text: string = decoder.decodeToString(new Uint8Array(buf.slice(0, readLen)));
      return text;
    } catch (err) {
      return ''; // 首次启动无文件
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
    }
  }

  /** 整份快照写盘（同步；失败只记日志，内存态不受影响） */
  private persist(): void {
    if (this.filePath.length === 0) {
      return; // 未 init：纯内存行为
    }
    const snapshot: string = this.toJson();
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(this.filePath, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE |
      fileIo.OpenMode.TRUNC);
      fileIo.writeSync(file.fd, snapshot);
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'persist failed: %{public}s', JSON.stringify(err));
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
    }
  }

  /** 保存草稿：空文本等价清除 */
  save(chatId: number, text: string): void {
    if (chatId === 0) {
      return;
    }
    const trimmed: string = text.trim();
    const existed: boolean = this.drafts.has(chatId);
    if (trimmed.length === 0) {
      if (existed) {
        this.drafts.delete(chatId);
        this.notifyChanged();
        this.persist();
      }
      return;
    }
    const current: string | undefined = this.drafts.get(chatId);
    if (current === trimmed) {
      return;
    }
    this.drafts.set(chatId, trimmed);
    this.notifyChanged();
    this.persist();
  }

  /** 恢复草稿到输入框：无草稿返回空串 */
  restore(chatId: number): string {
    const text: string | undefined = this.drafts.get(chatId);
    return text === undefined ? '' : text;
  }

  /** 发送成功后清除（含云端语义由 sendText 的 clear_draft 承担，这里只清本地） */
  clear(chatId: number): void {
    if (this.drafts.delete(chatId)) {
      this.notifyChanged();
      this.persist();
    }
  }

  /** 本地草稿预览文本（会话列表行用；无草稿返回空串） */
  draftOf(chatId: number): string {
    const text: string | undefined = this.drafts.get(chatId);
    return text === undefined ? '' : text;
  }

  /** 登出全清 */
  reset(): void {
    if (this.drafts.size === 0) {
      return;
    }
    this.drafts.clear();
    this.notifyChanged();
    this.persist();
    hilog.info(LOG_DOMAIN, TAG, 'reset');
  }

  addObserver(observer: DraftObserver): void {
    if (!this.observers.includes(observer)) {
      this.observers.push(observer);
    }
  }

  removeObserver(observer: DraftObserver): void {
    const index: number = this.observers.indexOf(observer);
    if (index >= 0) {
      this.observers.splice(index, 1);
    }
  }

  /** 内存 → JSON（chatId 用字符串键；标题里可能有任意字符，交给 JSON 转义） */
  private toJson(): string {
    const obj: Record<string, string> = {};
    this.drafts.forEach((text: string, chatId: number): void => {
      obj[`${chatId}`] = text;
    });
    return JSON.stringify(obj);
  }

  /** JSON → 内存（脏数据逐条跳过，不因一条坏草稿丢整份） */
  private loadFromJson(raw: string): void {
    let parsed: Record<string, string> | null = null;
    try {
      parsed = JSON.parse(raw) as Record<string, string>;
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'loadFromJson: bad json');
      return;
    }
    if (parsed === null) {
      return;
    }
    const keys: Array<string> = Object.keys(parsed);
    for (let i = 0; i < keys.length; i++) {
      const key: string = keys[i];
      const text: string | undefined = parsed[key];
      const chatId: number = Number(key);
      if (!Number.isFinite(chatId) || chatId === 0 || typeof text !== 'string' || text.length === 0) {
        continue;
      }
      this.drafts.set(chatId, text);
    }
    hilog.info(LOG_DOMAIN, TAG, 'loaded %{public}d drafts', this.drafts.size);
  }

  private notifyChanged(): void {
    for (const observer of this.observers) {
      try {
        observer();
      } catch (err) {
        hilog.error(LOG_DOMAIN, TAG, 'observer error: %{private}s', JSON.stringify(err));
      }
    }
  }
}
