/**
 * 自定义表情（F10）：把 textEntityTypeCustomEmoji 的 custom_emoji_id 换成贴纸图片。
 *
 * 契约：getCustomEmojiStickers{custom_emoji_ids: int64[]} → stickers[]（sticker 对象，
 *       含 format{webp|tgs|webm} + sticker:file + thumbnail:file）。
 * 渲染：webp → 直接 ImageSpan；tgs/webm → **行内无法播放动画**（Text 里嵌不了 Canvas），
 *       退化为静态缩略图（thumbnail），连缩略图都没有就保留原 emoji 字符。
 *
 * 红线：贴纸文件是用户内容，路径不进日志；只记 id 与数量。
 */
import { TdClient } from '../tdlib/TdClient';
import { TdUpdateRouter } from '../core/TdUpdateRouter';
import { TdUpdate, TdReq, TdField, TdType, ErrorType } from './TdConstants';
import { FileDownloadStore, DownloadPriority } from './FileDownloadStore';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'CustomEmojiStore';
const LOG_DOMAIN: number = 0x0012;
const REQUEST_TIMEOUT_MS: number = 8000;
/** 单次查询上限（官方建议批量查，避免一条消息触发 N 个请求） */
const MAX_IDS_PER_REQUEST: number = 50;

/** 单个自定义表情的本地投影 */
class EmojiEntry {
  emojiId: number = 0;
  /** 可直渲的静态图（webp 本体或缩略图） */
  imageFileId: number = 0;
  /** 本体是否为动画格式（tgs/webm → 行内只能用缩略图） */
  animated: boolean = false;
  /** 请求已发出（防重复） */
  requested: boolean = false;
}

export type CustomEmojiObserver = () => void;

export class CustomEmojiStore {
  private static instance: CustomEmojiStore | null = null;
  static getInstance(): CustomEmojiStore {
    if (CustomEmojiStore.instance === null) {
      CustomEmojiStore.instance = new CustomEmojiStore();
    }
    return CustomEmojiStore.instance;
  }

  private readonly entries: Map<number, EmojiEntry> = new Map();
  private readonly observers: Array<CustomEmojiObserver> = [];
  private started: boolean = false;
  private seq: number = 0;

  constructor() {
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    store.addObserver((fileId: number): void => {
      // 任一下载完成都通知一次：让含该 emoji 的气泡重算（Fragment 数量少，代价可接受）
      if (this.ownsFile(fileId)) {
        this.notify();
      }
    });
  }

  addObserver(observer: CustomEmojiObserver): void {
    if (!this.observers.includes(observer)) {
      this.observers.push(observer);
    }
  }

  removeObserver(observer: CustomEmojiObserver): void {
    const index: number = this.observers.indexOf(observer);
    if (index >= 0) {
      this.observers.splice(index, 1);
    }
  }

  /** 可直渲的图片 URI（空 = 尚无图，调用方保留原字符） */
  imageUri(emojiId: number): string {
    if (emojiId === 0) {
      return '';
    }
    const entry: EmojiEntry | undefined = this.entries.get(emojiId);
    if (entry === undefined) {
      return '';
    }
    if (entry.imageFileId === 0) {
      return '';
    }
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (!store.isReady(entry.imageFileId)) {
      return '';
    }
    return store.getReadyUri(entry.imageFileId);
  }

  /** 确保这批 id 有图可用（缺的合并成一次请求） */
  ensure(ids: Array<number>): void {
    const missing: Array<number> = [];
    for (const id of ids) {
      if (id === 0) {
        continue;
      }
      const entry: EmojiEntry | undefined = this.entries.get(id);
      if (entry === undefined) {
        const created: EmojiEntry = new EmojiEntry();
        created.emojiId = id;
        this.entries.set(id, created);
        missing.push(id);
        continue;
      }
      if (!entry.requested) {
        missing.push(id);
        continue;
      }
      // 已解析但图没下载/没就绪 → 触发下载
      this.ensureDownload(entry);
    }
    if (missing.length === 0) {
      return;
    }
    const batch: Array<number> = missing.slice(0, MAX_IDS_PER_REQUEST);
    for (const id of batch) {
      const entry: EmojiEntry | undefined = this.entries.get(id);
      if (entry !== undefined) {
        entry.requested = true;
      }
    }
    this.request(batch);
  }

  private request(ids: Array<number>): void {
    this.startRouting();
    this.seq += 1;
    const extra: string = `customEmoji_${this.seq}`;
    const idsValue: Array<Object> = [];
    for (const id of ids) {
      idsValue.push(id as Object);
    }
    const request: Record<string, Object> = {
      ['@type']: TdReq.GET_CUSTOM_EMOJI_STICKERS,
      'custom_emoji_ids': idsValue
    };
    request[TdField.EXTRA] = extra;
    hilog.info(LOG_DOMAIN, TAG, 'getCustomEmojiStickers: ids=%{public}d', ids.length);
    TdUpdateRouter.getInstance().waitForExtra(extra, REQUEST_TIMEOUT_MS)
      .then((update: Record<string, Object>): void => {
        const typeObj: Object | undefined = update[TdField.TYPE];
        if (typeof typeObj === 'string' && (typeObj as string) === ErrorType.INVALID) {
          hilog.warn(LOG_DOMAIN, TAG, 'custom emoji error: ids=%{public}d', ids.length);
          for (const id of ids) {
            const entry: EmojiEntry | undefined = this.entries.get(id);
            if (entry !== undefined) {
              entry.requested = false; // 允许下次重试
            }
          }
          this.notify();
          return;
        }
        this.applyStickers(update['stickers']);
        this.notify();
      })
      .catch((reason: string): void => {
        hilog.warn(LOG_DOMAIN, TAG, 'custom emoji timeout: ids=%{public}d %{public}s', ids.length, reason);
        for (const id of ids) {
          const entry: EmojiEntry | undefined = this.entries.get(id);
          if (entry !== undefined) {
            entry.requested = false;
          }
        }
        this.notify();
      });
    TdClient.getInstance().send(request);
  }

  /** stickers[] → 缓存（按返回顺序对应请求顺序，但更稳的是读 sticker 自身的 custom_emoji_id） */
  private applyStickers(raw: Object | undefined): void {
    if (!Array.isArray(raw)) {
      return;
    }
    const list: Array<Object> = raw as Array<Object>;
    for (const item of list) {
      const sticker: Record<string, Object> | null = this.asRecord(item);
      if (sticker === null) {
        continue;
      }
      const emojiId: number = this.readNumber(sticker, 'custom_emoji_id');
      if (emojiId === 0) {
        continue;
      }
      const entry: EmojiEntry = this.entries.get(emojiId) ?? new EmojiEntry();
      entry.emojiId = emojiId;
      entry.requested = true;
      const format: string = this.stickerFormat(sticker);
      entry.animated = format === TdType.STICKER_FORMAT_TGS || format === TdType.STICKER_FORMAT_WEBM;
      const body: Record<string, Object> | null = this.asRecord(sticker['sticker']);
      const thumb: Record<string, Object> | null = this.asRecord(sticker['thumbnail']);
      if (!entry.animated && body !== null) {
        entry.imageFileId = this.readNumber(body, 'id');
      } else if (thumb !== null) {
        entry.imageFileId = this.readNumber(thumb, 'id');
      } else if (body !== null) {
        // 动画格式但没有缩略图：行内退化不了，交给调用方保留原字符
        entry.imageFileId = 0;
      }
      this.entries.set(emojiId, entry);
      this.ensureDownload(entry);
    }
    hilog.info(LOG_DOMAIN, TAG, 'custom emoji resolved: n=%{public}d', list.length);
  }

  private ensureDownload(entry: EmojiEntry): void {
    const fileId: number = entry.imageFileId;
    if (fileId === 0) {
      return;
    }
    const store: FileDownloadStore = FileDownloadStore.getInstance();
    if (store.isReady(fileId) || store.isActive(fileId) || store.isFailed(fileId)) {
      return;
    }
    store.downloadFile(fileId,
      entry.animated ? DownloadPriority.THUMBNAIL : DownloadPriority.PHOTO, 0, 0);
  }

  private ownsFile(fileId: number): boolean {
    for (const entry of this.entries.values()) {
      if (entry.imageFileId === fileId && fileId !== 0) {
        return true;
      }
    }
    return false;
  }

  private stickerFormat(sticker: Record<string, Object>): string {
    const format: Record<string, Object> | null = this.asRecord(sticker['format']);
    if (format === null) {
      return '';
    }
    const typeObj: Object | undefined = format[TdField.TYPE];
    return typeof typeObj === 'string' ? typeObj as string : '';
  }

  private startRouting(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    // 目前只依赖 @extra 回复，无需额外 update 路由；保留入口便于后续接 updateStickerSet
  }

  private notify(): void {
    for (const observer of this.observers) {
      observer();
    }
  }

  private asRecord(value: Object | undefined): Record<string, Object> | null {
    if (value === undefined || value === null || typeof value !== 'object') {
      return null;
    }
    return value as Record<string, Object>;
  }

  private readNumber(source: Record<string, Object>, field: string): number {
    const value: Object | undefined = source[field];
    return typeof value === 'number' ? value as number : 0;
  }
}
