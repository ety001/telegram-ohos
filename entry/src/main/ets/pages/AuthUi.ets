/**
 * 登录流程页共享样式（M2；2026-12 接入主题：颜色 token 走 ThemeStore，与 ChatUi 同法）。
 * 浅色值复用 ThemeStore.LIGHT 表；登录页仅在未登录时出现，主题切换经页面重建生效。
 *
 * F38 附录（官方 login/intro 对齐，tdesktop-fidelity 实值）：
 * - 页面底整窗统一 windowBg 平铺（官方无浮卡结构）：day #FFFFFF / night #17212B；
 *   CARD_BG 语义 = 页面底（官方 intro 卡即整窗同色）。
 * - 输入框 = 页面底上的凹入 field：day 白底 + 黑 12% 描边；night windowBgOver 凹底无边。
 *   （tdesktop 两主题 palette 实值：windowBg #ffffff/#17212b、windowBgOver #f1f1f1/#232e3c、
 *   windowFg #000000/#f5f5f5）
 */
import { ThemeStore } from '../core/ThemeStore';

export class AuthUi {
  /** 页面底（官方整窗 windowBg 平铺——非浮卡色） */
  static get CARD_BG(): string { return ThemeStore.pick('PAGE_BG', '#17212B'); } // windowBg
  /** 输入框凹底（night=windowBgOver #232E3C；day=白，靠描边区分） */
  static get INPUT_BG(): string { return ThemeStore.pick('INPUT_FIELD_BG', '#232E3C'); }
  /** 输入框描边（day=黑 12% 浅灰线；night=透明，凹底自区分） */
  static get INPUT_BORDER(): string { return ThemeStore.pick('INPUT_FIELD_BORDER', '#00000000'); }
  static get ACCENT(): string { return ThemeStore.pick('ACCENT', '#5288C1'); } // windowBgActive
  static get ACCENT_DISABLED(): string { return ThemeStore.pick('ACCENT_DISABLED', '#2B5278'); }
  static get TEXT_PRIMARY(): string { return ThemeStore.pick('TEXT_PRIMARY', '#F5F5F5'); }
  static get TEXT_SECONDARY(): string { return ThemeStore.pick('TEXT_SECONDARY', '#708499'); } // windowSubTextFg
  static get TEXT_ERROR(): string { return ThemeStore.pick('BUBBLE_ERROR', '#EF5959'); } // windowTextFgError
  static get TEXT_OK(): string { return ThemeStore.pick('ONLINE_DOT', '#85DE85'); } // peer2 绿
  /** F38：卡片最大宽（窗口自适应——窄窗口撑满-边距，宽窗口封顶居中） */
  static readonly CARD_MAX_WIDTH: number = 520;
  static readonly CARD_WIDTH: number = 380;
  static readonly INPUT_HEIGHT: number = 44;
}
