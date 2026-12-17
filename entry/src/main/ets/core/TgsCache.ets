/**
 * TGS 贴纸数据解压（F11）：.tgs = gzip(lottie json)。
 *
 * HarmonyOS 侧没有现成 lottie 解码，动画交给 @ohos/lottie（MIT，OpenHarmony TPC 移植的 lottie-web）；
 * 这里只负责把 gzip 解开成 JSON 文本，并按 fileId 进程内缓存（同一贴纸只解一次）。
 *
 * 红线：贴纸内容是用户数据——路径不进日志，失败只记 fileId 与错误码。
 */
import { inflateGzip } from 'libtdnapi.so';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'TgsCache';
const LOG_DOMAIN: number = 0x0012;

export class TgsCache {
  /** fileId → 解压后的 lottie JSON 文本（进程内缓存，避免重复解析大 JSON） */
  private static readonly jsonByFileId: Map<number, string> = new Map();
  /** fileId → 进行中的解压（并发去重） */
  private static readonly inflight: Map<number, Promise<string>> = new Map();
  static getCached(fileId: number): string {
    const cached: string | undefined = TgsCache.jsonByFileId.get(fileId);
    return cached === undefined ? '' : cached;
  }

  /**
   * 解压 + 读取 lottie JSON。tgsPath = 沙盒绝对路径（不带 file://）。
   * 失败返回空串（调用方降级为静态缩略图）。
   */
  static async load(fileId: number, tgsPath: string): Promise<string> {
    const cached: string | undefined = TgsCache.jsonByFileId.get(fileId);
    if (cached !== undefined) {
      return cached;
    }
    const running: Promise<string> | undefined = TgsCache.inflight.get(fileId);
    if (running !== undefined) {
      return running;
    }
    const task: Promise<string> = TgsCache.inflate(fileId, tgsPath);
    TgsCache.inflight.set(fileId, task);
    try {
      return await task;
    } finally {
      TgsCache.inflight.delete(fileId);
    }
  }

  private static async inflate(fileId: number, tgsPath: string): Promise<string> {
    if (tgsPath.length === 0) {
      return '';
    }
    try {
      // .tgs = gzip(lottie json)；ArkTS 侧没有单文件 gzip 解压（zlib.decompressFile 只吃 zip），
      // 走 native inflateGzip（返回 JSON 文本）
      const json: string = inflateGzip(tgsPath);
      if (json.length === 0) {
        return '';
      }
      TgsCache.jsonByFileId.set(fileId, json);
      hilog.info(LOG_DOMAIN, TAG, 'tgs inflated: id=%{public}d json=%{public}d', fileId, json.length);
      return json;
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'tgs inflate failed: id=%{public}d err=%{public}s', fileId, `${err}`);
      return '';
    }
  }

}
