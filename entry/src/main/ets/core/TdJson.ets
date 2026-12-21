/**
 * TDLib JSON 对象读取辅助（收敛各 store/model 的重复私有实现）。
 *
 * 语义约定：
 * - asRecord：仅接受非 null、非数组的对象（数组一律视为非法 record；个别旧实现未排除数组，
 *   统一后属于行为修正）；
 * - readNumber：仅接受有限数字（Number.isFinite），其余一律 0；
 * - readString：仅接受 string，其余空串；
 * - readBool：仅接受 boolean，其余 false；
 * - readNumberOr：仅字段缺失/非数字时回退（0 是合法值，不再视为缺失——2026-12 修正）；
 * - readRecord 为组合读取。
 */
export class TdJson {
  /** 把任意 update 值收窄为 record；数组、null、原始值均返回 null */
  static asRecord(value: Object | undefined): Record<string, Object> | null {
    if (typeof value === 'object' && value !== null && !Array.isArray(value)) {
      return value as Record<string, Object>;
    }
    return null;
  }

  /** 读取对象字段并收窄为 record（字段本身为数组/null/原始值时返回 null） */
  static readRecord(source: Record<string, Object>, field: string): Record<string, Object> | null {
    return TdJson.asRecord(source[field]);
  }

  /** 读取有限数字字段；缺失、非数字、NaN/Infinity 均返回 0 */
  static readNumber(source: Record<string, Object>, field: string): number {
    const value: Object | undefined = source[field];
    if (typeof value === 'number' && Number.isFinite(value)) {
      return value;
    }
    return 0;
  }

  /**
   * 读取数字字段，0 视为缺失并回退 fallback。
   *
   * 注意：这是 MessageStore 的历史语义（0 与缺失不可区分），仅用于确实需要
   * 「0 → 默认值」的字段（如贴纸宽高 512）。普通数值读取请用 readNumber。
   * 待业务侧明确“0 是否为合法值”后可另行修正，本次保持行为不变。
   */
  static readNumberOr(source: Record<string, Object>, field: string, fallback: number): number {
    const value: Object | undefined = source[field];
    if (typeof value === 'number' && Number.isFinite(value)) {
      return value;
    }
    return fallback;
  }

  /** 读取字符串字段；缺失或非字符串返回空串 */
  static readString(source: Record<string, Object>, field: string): string {
    const value: Object | undefined = source[field];
    return typeof value === 'string' ? value : '';
  }

  /** 读取布尔字段；缺失或非布尔返回 false */
  static readBool(source: Record<string, Object>, field: string): boolean {
    const value: Object | undefined = source[field];
    return typeof value === 'boolean' ? value : false;
  }

  /** 把任意值收窄为有限数字，否则回退 fallback */
  static asNumber(value: Object | undefined, fallback: number): number {
    return typeof value === 'number' && Number.isFinite(value) ? value : fallback;
  }
}
