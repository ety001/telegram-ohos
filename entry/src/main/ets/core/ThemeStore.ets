/**
 * 主题（深色 / 浅色）单例（F20）。
 *
 * 配色来源：`Telegram/Resources/day-blue.tdesktop-theme` 里的 colors.tdesktop-theme（官方日间
 * 主题）+ tdesktop Night palette 实测值（深色档沿用 ChatUi 既有常量）。
 * 落盘：`filesDir/theme.json`（与 DraftStore 同法——本机 preferences 的 put/flush 不 resolve）。
 * 生效方式：ChatUi 的颜色 token 为普通 getter 读本单例，**不参与 ArkUI 脏检查**
 * （V1 依赖是 build 读取追踪，未读状态不会触发重绘）——切换主题由 ThemeStore.setMode
 * 自增 AppStorage `uiThemeRev`，各路由页根部的 ThemeRebuild 容器按奇偶整页重挂载，
 * 配色原地瞬时生效且页面栈保留（2026-12-22 起，替代原 router.clear()+replaceUrl）。
 */
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'ThemeStore';
const LOG_DOMAIN: number = 0x0012;
const FILE_NAME: string = 'theme.json';

class ThemeMode {
  static readonly DARK: string = 'dark';
  static readonly LIGHT: string = 'light';
}

/** 主题模式存 AppStorage（跨 UIAbility/页面共享；本机验证过单例字段在 ability 与页面侧
 *  不共享，故真源放 AppStorage，ProfileStore 类字段只作落盘路径与便捷封装） */
const KEY_MODE: string = 'uiThemeMode';
/** 主题代次：每次真实切换自增；ThemeRebuild 按奇偶整页重挂载（F20 原地瞬时生效） */
const KEY_REV: string = 'uiThemeRev';

export class ThemeStore {
  private static instance: ThemeStore | null = null;
  private dir: string = '';

  static getInstance(): ThemeStore {
    if (ThemeStore.instance === null) {
      ThemeStore.instance = new ThemeStore();
    }
    return ThemeStore.instance;
  }

  /** 浅色档配色（键 = ChatUi token 名；缺省回退 ChatUi 传进来的深色值） */
  private static readonly LIGHT: Record<string, string> = ((): Record<string, string> => {
    const m: Record<string, string> = {};
    // 主体窗格（day-blue：windowBg / windowBgOver / historyComposeAreaBg）
    m['NAV_BG'] = '#FFFFFF';
    m['LIST_BG'] = '#FFFFFF';
    m['CHAT_BG'] = '#E6EBEE';
    m['SEARCH_BG'] = '#F1F1F1';
    m['PAGE_BG'] = '#FFFFFF'; // F17/F38：官方 login/intro 整窗 windowBg（day #ffffff）
    m['INPUT_FIELD_BG'] = '#FFFFFF'; // 官方浅色输入框白底（凹入靠描边区分）
    m['INPUT_FIELD_BORDER'] = '#1F000000'; // 官方浅色输入框浅灰描边（windowFg 黑 12% 近似）
    m['INPUT_BG'] = '#FFFFFF';
    m['ACCENT'] = '#3390EC';
    m['ACCENT_DISABLED'] = '#A9D4F0'; // 浅色禁用按钮（day-blue 系按钮灰化近似）
    m['SPOILER_BG'] = '#1F000000'; // F37 剧透遮罩（windowFg 黑 12%，白/绿气泡上可辨）
    m['QUOTE_BG'] = '#0D000000'; // F37 引用块微底色（windowFg 黑 5%）
    m['TEXT_PRIMARY'] = '#000000';
    m['TEXT_SECONDARY'] = '#999999';
    m['ICON_FG'] = '#A0A0A0';
    m['ROW_PRESSED_BG'] = '#E5E5E5';
    // 会话行（dialogsBgActive #419fd9 / dialogsBgOver）
    m['LIST_ROW_ACTIVE'] = '#419FD9';
    m['LIST_ROW_HOVER'] = '#F1F1F1';
    m['BADGE_BG'] = '#3390EC';
    m['BADGE_MUTED_BG'] = '#BBBBBB';
    m['DRAFT_LOCAL'] = '#DD4B39';
    m['HIGHLIGHT_BG'] = '#33BBE1FC';
    // 气泡（msgInBg = windowBg / msgOutBg）
    m['BUBBLE_IN'] = '#FFFFFF';
    m['BUBBLE_OUT'] = '#EFFDDE';
    m['BUBBLE_SHADOW_IN'] = '#29748EA2'; // day-base msgInShadow #748ea229
    m['BUBBLE_SHADOW_OUT'] = '#1D3AC346'; // day-base msgOutShadow #3ac3461d
    m['BUBBLE_ERROR'] = '#CC2929';
    m['DATE_TEXT_IN'] = '#A0ACB6';
    m['DATE_TEXT_OUT'] = '#86A8C2';
    m['BUBBLE_TEXT_OUT'] = '#000000'; // historyTextOutFg = windowFg
    m['WAVE_IN_ACTIVE'] = '#3390EC'; // msgWaveformInActive = windowBgActive
    m['WAVE_IN_INACTIVE'] = '#D4DEE6'; // msgWaveformInInactive
    m['WAVE_OUT_ACTIVE'] = '#5EBD66'; // msgWaveformOutActive
    m['WAVE_OUT_INACTIVE'] = '#ADE3AE'; // msgWaveformOutInactive
    m['SERVICE_TEXT_IN'] = '#168ACD';
    m['SERVICE_TEXT_OUT'] = '#168ACD';
    m['LINK_IN'] = '#168ACD';
    m['LINK_OUT'] = '#168ACD';
    m['ONLINE_FG'] = '#168ACD';
    m['ONLINE_DOT'] = '#4DC920';
    m['LIST_PREVIEW'] = '#999999';
    m['LIST_TIME'] = '#999999';
    m['LIST_SERVICE'] = '#168ACD';
    m['POLL_BAR'] = '#E4EAF0';
    m['DIVIDER'] = '#E5E5E5';
    m['STATUS_FG'] = '#999999';
    m['PINNED_BG'] = '#F1F1F1';
    return m;
  })();

  init(filesDir: string): void {
    this.dir = filesDir;
    const path: string = `${filesDir}/${FILE_NAME}`;
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      const content: string = fileIo.readTextSync(path);
      if (content.indexOf('"light"') >= 0) {
        AppStorage.setOrCreate<string>(KEY_MODE, ThemeMode.LIGHT);
      }
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'theme read failed');
    }
  }

  isLight(): boolean {
    return this.getMode() === ThemeMode.LIGHT;
  }

  getMode(): string {
    const m: string | undefined = AppStorage.get<string>(KEY_MODE);
    return m === undefined ? ThemeMode.DARK : m;
  }

  /** 切换并落盘（失败仅记日志；内存态已生效）。真实变化时自增 uiThemeRev 驱动整页重建 */
  setMode(mode: string): void {
    const next: string = mode === ThemeMode.LIGHT ? ThemeMode.LIGHT : ThemeMode.DARK;
    if (this.getMode() === next) {
      return;
    }
    AppStorage.setOrCreate<string>(KEY_MODE, next);
    const prevRev: number | undefined = AppStorage.get<number>(KEY_REV);
    AppStorage.setOrCreate<number>(KEY_REV, prevRev === undefined ? 1 : prevRev + 1);
    const path: string = `${this.dir}/${FILE_NAME}`;
    if (this.dir.length === 0) {
      return;
    }
    try {
      const file: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(file.fd, `{"mode":"${next}"}`);
      fileIo.closeSync(file);
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'theme write failed');
    }
  }

  /** ChatUi token 取值：浅色档查表，其余回退深色常量 */
  static pick(key: string, dark: string): string {
    const store: ThemeStore = ThemeStore.getInstance();
    if (!store.isLight()) {
      return dark;
    }
    const v: string | undefined = ThemeStore.LIGHT[key];
    return v === undefined ? dark : v;
  }
}
