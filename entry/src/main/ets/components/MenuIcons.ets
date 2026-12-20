/**
 * 菜单项前置图标（HM Symbol 单色 18 号）——会话行菜单/顶栏菜单/消息菜单共用一份，
 * 统一规格入口，避免三处各写一个同构 helper。
 */
import { SymbolGlyphModifier } from '@kit.ArkUI';

export function menuIconModifier(symbol: Resource, color: string): SymbolGlyphModifier {
  return new SymbolGlyphModifier(symbol)
    .fontColor([color])
    .fontSize(18);
}
