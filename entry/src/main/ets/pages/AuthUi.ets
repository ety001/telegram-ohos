/**
 * 登录流程页共享样式（M2；2026-12 接入主题：颜色 token 走 ThemeStore，与 ChatUi 同法）。
 * 浅色值复用 ThemeStore.LIGHT 表；登录页仅在未登录时出现，主题切换经页面重建生效。
 */
import { ThemeStore } from '../core/ThemeStore';

export class AuthUi {
  static get CARD_BG(): string { return ThemeStore.pick('SEARCH_BG', '#232E3C'); } // windowBgOver
  static get INPUT_BG(): string { return ThemeStore.pick('INPUT_BG', '#182533'); } // msgInBg（输入框凹底）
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
