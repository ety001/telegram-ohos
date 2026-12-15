/**
 * 位置 / 场地 / 联系人消息模型（F06）。
 *
 * TDLib 1.8.63 schema：
 *   messageLocation { location{latitude,longitude,horizontal_accuracy,heading?}, live_period, expires_in, ... }
 *   messageVenue    { venue{location, title, address, provider, id, type} }
 *   messageContact  { contact{phone_number, first_name, last_name, user_id, vcard} }
 *
 * 视觉口径：tdesktop 5.7.2
 * - 位置：官方为地图图片（MapKit 瓦片）+ 图钉；本项目无地图 SDK，按官方「地图加载中」态渲染
 *   ——灰底方块 + 中心图钉 + 下方场地名/地址（或坐标）文字（见 `docs/todo/F06-location-contact.md`）
 * - 联系人：`history_view_contact.cpp` —— 头像 42 + 名字/电话行 + 底部按钮行（36 高，上下描边）
 */

/** 位置消息（含场地信息） */
export class LocationModel {
  latitude: number = 0;
  longitude: number = 0;
  /** 是否存在场地（venue）信息 */
  hasVenue: boolean = false;
  venueTitle: string = '';
  venueAddress: string = '';
  venueProvider: string = '';
  /** 实时位置时长（0 = 静态位置） */
  livePeriod: number = 0;
  /** 实时位置剩余秒数（0 = 已结束或非实时） */
  expiresIn: number = 0;

  isLive(): boolean {
    return this.livePeriod > 0;
  }

  /** 坐标文本（6 位小数，官方同精度展示） */
  coordinatesText(): string {
    return `${this.latitude.toFixed(6)}, ${this.longitude.toFixed(6)}`;
  }

  /** 卡片主标题：场地名 > 坐标 */
  titleText(): string {
    return this.hasVenue && this.venueTitle.length > 0 ? this.venueTitle : this.coordinatesText();
  }

  /** 卡片副标题：场地地址 > （实时位置时长提示） */
  subtitleText(): string {
    if (this.hasVenue && this.venueAddress.length > 0) {
      return this.venueAddress;
    }
    if (this.isLive()) {
      if (this.expiresIn > 0) {
        const minutes: number = Math.ceil(this.expiresIn / 60);
        return `实时位置 · 剩余 ${minutes} 分钟`;
      }
      return '实时位置';
    }
    return '';
  }
}

/** 联系人消息 */
export class ContactModel {
  phoneNumber: string = '';
  firstName: string = '';
  lastName: string = '';
  /** 已知用户 id（0 = 未注册用户/仅 vcard） */
  userId: number = 0;
  vcard: string = '';

  /** 展示名（姓 + 名，官方顺序 first last） */
  displayName(): string {
    const full: string = `${this.firstName} ${this.lastName}`.trim();
    return full.length > 0 ? full : this.phoneNumber;
  }

  /** 头像首字母（无名字时用 # ） */
  initial(): string {
    const name: string = this.firstName.length > 0 ? this.firstName : this.lastName;
    return name.length > 0 ? name.substring(0, 1).toUpperCase() : '#';
  }
}
