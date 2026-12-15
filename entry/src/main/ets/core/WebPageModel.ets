/**
 * 网页链接预览模型（F07）。
 *
 * TDLib 1.8.63 实测（字段名是 `link_preview`，不是旧版 `web_page`）：
 *   linkPreview { url, display_url, site_name, title, author,
 *                 description:formattedText,
 *                 type:{@type:linkPreviewTypePhoto, photo:{sizes:[{type:"m"/"x"/"y", photo:file, width, height}]}},
 *                 has_large_media, show_large_media, show_media_above_description, ... }
 *
 * 视觉口径：tdesktop 5.7.2 `history/view/media/history_view_web_page.cpp`
 * + `ui/chat/chat.style`：
 * - 标题 `webPageTitleStyle`（semibold，14）、描述 `webPageDescriptionStyle`（14 regular）
 * - 站点名：msgDateFg 小字（官方大写）
 * - 缩略图与文字间距 `webPagePhotoDelta` 8
 * - 卡片与正文间距 `mediaInBubbleSkip` 5
 * - 大图模式（`show_large_media` 或 type 适合大图）：图在上满宽，文字在下
 */
export class WebPageModel {
  url: string = '';
  displayUrl: string = '';
  /** 页面类型 @type（webPageTypeArticle / webPageTypeVideo 等，目前仅作大图判定参考） */
  pageType: string = '';
  siteName: string = '';
  title: string = '';
  description: string = '';
  /** 预览缩略图（photo.small）file id，0 = 无图 */
  thumbFileId: number = 0;
  /** 大图（photo.sizes 中最大档）file id，0 = 无大图 */
  bigFileId: number = 0;
  thumbWidth: number = 0;
  thumbHeight: number = 0;
  bigWidth: number = 0;
  bigHeight: number = 0;
  hasLargeMedia: boolean = false;
  showLargeMedia: boolean = false;

  /** 是否有可显示的文字区（标题/描述/站点名任一非空） */
  hasText(): boolean {
    return this.siteName.length > 0 || this.title.length > 0 || this.description.length > 0;
  }

  /** 是否走大图布局：官方 show_large_media 且确有大图 */
  largeLayout(): boolean {
    return this.showLargeMedia && this.bigFileId !== 0 && this.hasLargeMedia;
  }

  /** 展示用主机名（无 displayUrl 时从 url 粗提） */
  hostText(): string {
    if (this.siteName.length > 0) {
      return this.siteName;
    }
    const display: string = this.displayUrl.length > 0 ? this.displayUrl : this.url;
    const stripped: string = display.replace('https://', '').replace('http://', '');
    const slash: number = stripped.indexOf('/');
    return slash > 0 ? stripped.substring(0, slash) : stripped;
  }
}
