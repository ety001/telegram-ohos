/**
 * 静态地图取图（F06 增强，高德 Web 服务）。
 *
 * 开关语义：**高德 Key 即开关**——
 * - 未配置 Key：`available()` 返回 false，位置气泡保持灰底卡片 + 定位点（原行为）；
 * - 已配置 Key：按坐标拉 `restapi.amap.com/v3/staticmap` 静态图，缓存到应用 cacheDir，
 *   后续同一坐标+尺寸直接命中缓存（离线/限流时也能显示上次的图）。
 *
 * 合规：
 * - 底图版权归高德，图片右下角由官方服务自带水印，气泡另加「© 高德地图」角标；
 * - Key 由用户在设置页填写（Preferences 存储），不入仓库、不硬编码。
 *
 * 失败语义：网络失败 / HTTP 非 200 / 返回非图片（高德出错返回 JSON）→ 一律返回 ''，
 * 调用方回退灰底卡片，绝不抛异常打断消息流。
 */
import { http } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ConfigStore } from './ConfigStore';

const TAG: string = 'StaticMap';
const LOG_DOMAIN: number = 0x0012;

/** 高德静态图接口（scale=2 出高分辨率图，size 上限 1024×1024 像素） */
const AMAP_STATIC_URL: string = 'https://restapi.amap.com/v3/staticmap';

export class StaticMapProvider {
  private static cacheDir: string = '';
  /** 已确认的 Key（首次异步读配置后缓存，避免每帧读 Preferences） */
  private static key: string = '';
  private static keyLoaded: boolean = false;
  private static keyPromise: Promise<string> | null = null;

  /** EntryAbility.onCreate 调用（cacheDir 用于落盘缓存） */
  static init(cacheDir: string): void {
    StaticMapProvider.cacheDir = cacheDir;
  }

  /** 读取并缓存 Key（空串 = 未启用） */
  static ready(): Promise<string> {
    if (StaticMapProvider.keyLoaded) {
      return Promise.resolve(StaticMapProvider.key);
    }
    if (StaticMapProvider.keyPromise !== null) {
      return StaticMapProvider.keyPromise;
    }
    StaticMapProvider.keyPromise = ConfigStore.getMapKey()
      .then((key: string): string => {
        StaticMapProvider.key = key;
        StaticMapProvider.keyLoaded = true;
        StaticMapProvider.keyPromise = null;
        return key;
      })
      .catch((err: Error): string => {
        hilog.warn(LOG_DOMAIN, TAG, 'load key failed: %{public}s', err.message);
        StaticMapProvider.keyLoaded = true;
        StaticMapProvider.keyPromise = null;
        return '';
      });
    return StaticMapProvider.keyPromise;
  }

  /** 设置页保存后调用：丢弃缓存，下次重新读取 */
  static invalidateKey(): void {
    StaticMapProvider.key = '';
    StaticMapProvider.keyLoaded = false;
    StaticMapProvider.keyPromise = null;
  }

  /** 当前是否启用静态地图（有 Key 才启用） */
  static available(): Promise<boolean> {
    return StaticMapProvider.ready().then((key: string): boolean => key.length > 0);
  }

  /** 缓存文件路径（同一坐标 + 尺寸复用） */
  private static cachePath(lat: number, lng: number, widthPx: number, heightPx: number): string {
    const name: string = `map_${lat.toFixed(5)}_${lng.toFixed(5)}_${widthPx}x${heightPx}.png`;
    return `${StaticMapProvider.cacheDir}/${name}`;
  }

  /**
   * 取静态地图本地路径（沙盒绝对路径）；未配置 Key 或失败返回 ''。
   * widthPx/heightPx 为**像素**（高德 size 参数单位）。
   */
  static imagePath(lat: number, lng: number, widthPx: number, heightPx: number): Promise<string> {
    return StaticMapProvider.ready().then((key: string): Promise<string> => {
      if (key.length === 0 || StaticMapProvider.cacheDir.length === 0) {
        return Promise.resolve('');
      }
      const path: string = StaticMapProvider.cachePath(lat, lng, widthPx, heightPx);
      if (fileIo.accessSync(path)) {
        return Promise.resolve(path);
      }
      const url: string = `${AMAP_STATIC_URL}?location=${lng.toFixed(6)},${lat.toFixed(6)}` +
        `&zoom=15&size=${widthPx}*${heightPx}&scale=2` +
        `&markers=mid,,A:${lng.toFixed(6)},${lat.toFixed(6)}&key=${key}`;
      return StaticMapProvider.download(url, path);
    });
  }

  /** 图片魔数判定：PNG(89 50 4E 47) / JPEG(FF D8 FF) / GIF / WebP(RIFF…WEBP) */
  private static isImageBytes(bytes: ArrayBuffer): boolean {
    if (bytes.byteLength < 12) {
      return false;
    }
    const view: Uint8Array = new Uint8Array(bytes);
    const isPng: boolean = view[0] === 0x89 && view[1] === 0x50 && view[2] === 0x4E && view[3] === 0x47;
    const isJpeg: boolean = view[0] === 0xFF && view[1] === 0xD8 && view[2] === 0xFF;
    const isGif: boolean = view[0] === 0x47 && view[1] === 0x49 && view[2] === 0x46;
    const isWebp: boolean = view[0] === 0x52 && view[1] === 0x49 && view[8] === 0x57 && view[9] === 0x45;
    return isPng || isJpeg || isGif || isWebp;
  }

  /** 下载到 path；校验响应体是图片（高德出错返回 JSON） */
  private static download(url: string, path: string): Promise<string> {
    const request: http.HttpRequest = http.createHttp();
    return request.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: 8000,
      readTimeout: 10000
    }).then((response: http.HttpResponse): string => {
      request.destroy();
      if (response.responseCode !== http.ResponseCode.OK) {
        hilog.warn(LOG_DOMAIN, TAG, 'staticmap http %{public}d', response.responseCode);
        return '';
      }
      const bytes: ArrayBuffer = response.result as ArrayBuffer;
      if (bytes === undefined || bytes.byteLength === 0) {
        hilog.warn(LOG_DOMAIN, TAG, 'staticmap empty body');
        return '';
      }
      // 以文件魔数判定图片（高德 Key 无效/配额超限时返回 JSON 错误体，
      // 且响应头 Content-Type 可能缺失，故不仅凭 header 判断）
      if (!StaticMapProvider.isImageBytes(bytes)) {
        const contentType: string = `${response.header['Content-Type'] ?? response.header['content-type'] ?? ''}`;
        hilog.warn(LOG_DOMAIN, TAG, 'staticmap non-image body: %{public}d bytes type=%{public}s',
          bytes.byteLength, contentType);
        return '';
      }
      const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      try {
        fileIo.writeSync(file.fd, bytes);
      } finally {
        fileIo.closeSync(file);
      }
      hilog.info(LOG_DOMAIN, TAG, 'staticmap cached: %{public}d bytes', bytes.byteLength);
      return path;
    }).catch((err: Error): string => {
      request.destroy();
      hilog.warn(LOG_DOMAIN, TAG, 'staticmap download failed: %{public}s', err.message);
      return '';
    });
  }
}
