/**
 * TGS 动画贴纸渲染（F11）：Canvas + @ohos/lottie 播放 gzip 解压后的 lottie JSON。
 *
 * 生命周期：aboutToAppear 里解压 + loadAnimation；aboutToDisappear 销毁动画
 * （贴纸列表滚动会频繁创建/销毁，不销毁会持续吃 CPU 并泄漏）。
 * 失败（解压失败 / JSON 非法）回调 onFailed，由调用方降级为静态缩略图。
 */
import lottie, { AnimationItem } from '@ohos/lottie';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TgsCache } from '../core/TgsCache';

const TAG: string = 'TgsStickerView';
const LOG_DOMAIN: number = 0x0012;

@Component
export struct TgsStickerView {
  /** 贴纸文件 id（解压缓存键） */
  fileId: number = 0;
  /** .tgs 沙盒绝对路径 */
  tgsPath: string = '';
  /** 展示边长（vp） */
  displaySize: number = 140;
  /** 是否播放（false = 暂停；列表滚出视口时由调用方置 false，省 CPU/电量） */
  @Prop @Watch('onPlayingChanged') playing: boolean = true;
  /** 解压/解析失败回调（调用方切回静态图） */
  onFailed: () => void = () => {};
  /** Canvas 上下文 id（同页多个动画要唯一） */
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private item: AnimationItem | null = null;
  private destroyed: boolean = false;
  private canvasReady: boolean = false;

  aboutToDisappear(): void {
    this.destroyed = true;
    this.release();
  }

  /** playing 变化（滚动进出视口）→ 暂停/续播；未加载完则忽略（load 时按当前值设 autoplay） */
  onPlayingChanged(): void {
    if (!this.canvasReady || this.item === null) {
      return;
    }
    try {
      if (this.playing) {
        this.item.play();
      } else {
        this.item.pause();
      }
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'play/pause failed: %{public}s', `${err}`);
    }
  }

  private release(): void {
    if (this.item !== null) {
      try {
        this.item.destroy();
      } catch (err) {
        hilog.warn(LOG_DOMAIN, TAG, 'destroy failed: %{public}s', `${err}`);
      }
      this.item = null;
    }
  }

  private load(): void {
    // 路径/尺寸缺失时直接判失败，避免建出空 taskpool 动画白跑 CPU
    if (this.fileId === 0 || this.tgsPath.length === 0 || this.displaySize <= 0) {
      this.onFailed();
      return;
    }
    const cached: string = TgsCache.getCached(this.fileId);
    if (cached.length > 0) {
      this.play(cached);
      return;
    }
    TgsCache.load(this.fileId, this.tgsPath).then((json: string): void => {
      if (this.destroyed) {
        return;
      }
      if (json.length === 0) {
        this.onFailed();
        return;
      }
      this.play(json);
    });
  }

  private play(json: string): void {
    if (this.destroyed || this.item !== null) {
      return;
    }
    try {
      const data: Object = JSON.parse(json) as Object;
      this.item = lottie.loadAnimation({
        container: this.ctx,
        renderer: 'canvas',
        loop: true,
        autoplay: this.playing,
        name: `tgs_${this.fileId}`,
        animationData: data
      });
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'loadAnimation failed: %{public}s', `${err}`);
      this.onFailed();
    }
  }

  build() {
    Canvas(this.ctx)
      .width(this.displaySize)
      .height(this.displaySize)
      .onReady((): void => {
        // 只在这里加载：aboutToAppear 阶段 Canvas 还没就绪，lottie 拿不到可绘制上下文
        this.canvasReady = true;
        this.load();
      })
  }
}
