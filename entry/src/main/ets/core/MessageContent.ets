/**
 * 消息内容媒体提取（M3-media）：TDLib message.content → 视图友好的结构化信息。
 *
 * TL 契约（1.8.63 td_api.tl@f06b0bac 逐条核对，schema 版本差异高发区）：
 * - messagePhoto photo:photo video:video caption:formattedText ...：photo 自带 video 字段
 *   （动画贴纸"弹跳"用，1.8.63 引入），纯图片展示忽略；
 * - photo = has_stickers / minithumbnail:minithumbnail / sizes:vector<photoSize>（注意：无 id 字段，
 *   id 是后版 schema 才回加的）；
 * - photoSize = type / photo:file / width / height / progressive_sizes（渐进式 JPEG 前缀字节数组）；
 * - video / document / animation 的缩略图统一为 thumbnail 类型
 *   （format:ThumbnailFormat / width / height / file:file）——不是旧文档里的 photoSize，字段名是 file；
 * - minithumbnail.data 为 base64 的 JPEG（TL bytes → JSON 字符串），Image 可直接拼 data URI 显示；
 * - voiceNote = duration / waveform / mime_type / speech_recognition_result / voice:file。
 *
 * 本文件只做纯数据投影（不改 TDLib 原对象），视图模型与下载状态由消费侧组装。
 * M3-notifications 增补 previewTextOf/contentPlaceholderOf：单行预览提取下沉 core，
 * 会话列表行（ChatUi）与本地通知正文（NotificationService）共用一份。
 */
import { TdField, TdMessageContent, TdType } from './TdConstants';
import { PollModel, PollOptionModel, finalizePoll } from './PollModel';
import { LocationModel, ContactModel } from './PlaceModel';
import { WebPageModel } from './WebPageModel';
import { ChatListStore } from './ChatListStore';
import { UserStore } from './UserStore';

/** photoSize 投影（保留原 file 对象引用：FileDownloadStore.trackFile 需要完整 local 状态做种子） */
class PhotoSizeInfo {
  fileId: number = 0;
  width: number = 0;
  height: number = 0;
  /** TDLib file 原对象（含 local.is_downloading_completed / local.path，可为 null） */
  file: Record<string, Object> | null = null;
}

export class PhotoInfo {
  /** minithumbnail.data（裸 base64，未拼前缀）；空串 = 无缩略图 */
  miniData: string = '';
  /** 选中的展示尺寸（宽 ≤1080 中最大者） */
  selected: PhotoSizeInfo | null = null;
}

export class VideoInfo {
  fileId: number = 0;
  fileName: string = '';
  mimeType: string = '';
  durationSeconds: number = 0;
  width: number = 0;
  height: number = 0;
  miniData: string = '';
  /** thumbnail.file（1.8.63 为 thumbnail 类型，字段名 file；后版才叫 photo） */
  thumbFile: Record<string, Object> | null = null;
  thumbFileId: number = 0;
  thumbWidth: number = 0;
  thumbHeight: number = 0;
  videoFile: Record<string, Object> | null = null;
}

export class DocumentInfo {
  fileId: number = 0;
  fileName: string = '';
  mimeType: string = '';
  sizeBytes: number = 0;
  docFile: Record<string, Object> | null = null;
}

export class VoiceInfo {
  durationSeconds: number = 0;
  /** 波形 base64（voiceNote.waveform；空串 = 无波形，UI 降级纯时长条） */
  waveform: string = '';
  /** 未听标记（messageVoiceNote.is_listened=false 时 UI 显示蓝点） */
  isListened: boolean = true;
  /** 语音本体 file（FileDownloadStore.trackFile 种子用） */
  voiceFile: Record<string, Object> | null = null;
  voiceFileId: number = 0;
  /**
   * F13 语音转写状态：'none' = 未转写 / 'pending' = 转写中（含部分结果）/ 'text' = 有结果 / 'error' = 失败。
   * 来源 voiceNote.speech_recognition_result（TDLib 侧转写完成后随 updateMessageContent 推回）。
   */
  transcriptState: string = 'none';
  /** 转写文本（pending 时是部分结果，text 时是完整文本） */
  transcript: string = '';
}

/** 音频（音乐）信息投影（M6-6） */
export class AudioInfo {
  durationSeconds: number = 0;
  title: string = '';
  performer: string = '';
  fileName: string = '';
  audioFile: Record<string, Object> | null = null;
  audioFileId: number = 0;
}

export class AnimationInfo {
  fileName: string = '';
  width: number = 0;
  height: number = 0;
  /** GIF/动图 mime（image/gif 可 Image 直渲自动播放；video/mp4 走播放器） */
  mimeType: string = '';
  /** minithumbnail 裸 base64（先行显示） */
  miniData: string = '';
  /** thumbnail.file（非 GIF 动图的静态封面） */
  thumbFile: Record<string, Object> | null = null;
  thumbFileId: number = 0;
  /** 动图本体 file */
  animFile: Record<string, Object> | null = null;
  animFileId: number = 0;
}

/** 贴纸信息投影（M6-7；webp 静态直渲 / tgs·webm 缩略图占位+动效角标） */
export class StickerInfo {
  /** sticker.format @type（stickerFormatWebp/Tgs/Webm） */
  formatType: string = '';
  emoji: string = '';
  width: number = 0;
  height: number = 0;
  /** 贴纸本体 file（webp 直渲目标） */
  stickerFile: Record<string, Object> | null = null;
  stickerFileId: number = 0;
  /** thumbnail.file（tgs/webm 静态占位） */
  thumbFile: Record<string, Object> | null = null;
  thumbFileId: number = 0;
}

/** 回复引用定位（M6-2；message.reply_to → messageReplyToMessage 投影） */
export class ReplyRef {
  chatId: number = 0;
  messageId: number = 0;
  /** 跨会话回复时 origin 可能携带名称/来源（同会话恒 null） */
  origin: Record<string, Object> | null = null;
  /** 跨会话回复时源消息内容预览（同会话恒 null） */
  content: Record<string, Object> | null = null;
}

/** 气泡媒体分支类型（model.mediaKind 取值） */
export class MediaKind {
  static readonly NONE: string = 'none';
  static readonly PHOTO: string = 'photo';
  static readonly VIDEO: string = 'video';
  static readonly DOCUMENT: string = 'document';
  static readonly VOICE: string = 'voice';
  static readonly ANIMATION: string = 'animation';
  static readonly STICKER: string = 'sticker';
  static readonly AUDIO: string = 'audio';
}

export class MessageContent {
  /** 气泡展示上限：超过 1080 宽的 photoSize 不选（TDLib sizes 最大档常见 1280/2560，直接全尺寸拉流量） */
  static readonly PHOTO_MAX_WIDTH: number = 1080;

  /** content['@type'] → 媒体分支；文本/未知类型返回 NONE */
  /** 服务消息类型集合（F28）：居中提示条，不进气泡/头像布局 */
  private static readonly SERVICE_TYPES: Set<string> = new Set<string>([
    'messageBasicGroupChatCreate',
    'messageSupergroupChatCreate',
    'messageChatChangeTitle',
    'messageChatChangePhoto',
    'messageChatDeletePhoto',
    'messageChatAddMembers',
    'messageChatJoinByLink',
    'messageChatJoinByRequest',
    'messageChatDeleteMember',
    'messageChatUpgradeTo',
    'messageChatUpgradeFrom',
    'messagePinMessage',
    'messageChatSetMessageAutoDeleteTime',
    'messageChatSetTheme',
    'messageContactRegistered',
    'messageCustomServiceAction',
    'messageScreenshotTaken',
    'messageChatHasProtectedContentDisable',
    'messageChatHasProtectedContentEnable',
    'messageChatSetBackground',
    'messageChatDeleteBackground',
    'messageChatSetTtl',
    'messageExpiredPhoto',
    'messageExpiredVideo',
    'messageExpiredVideoNote',
    'messageExpiredVoiceNote'
  ]);

  static isServiceContent(content: Record<string, Object> | null): boolean {
    if (content === null) {
      return false;
    }
    const typeObj: Object | undefined = content[TdField.TYPE];
    return typeof typeObj === 'string' && MessageContent.SERVICE_TYPES.has(typeObj as string);
  }

  /**
   * 服务消息文案（F28）：与 tdesktop history 服务消息语义对齐的中文短句。
   * 拿不到用户/标题时退化为不含专名的通用句式（**不要**显示成「不支持的消息」）。
   */
  static serviceTextOf(message: Record<string, Object>): string {
    const content: Record<string, Object> | null = MessageContent.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return '';
    }
    const type: string = MessageContent.readString(content, TdField.TYPE);
    if (!MessageContent.SERVICE_TYPES.has(type)) {
      return ''; // 非服务消息：绝不能落到「服务消息」兜底，否则所有消息都会变居中提示条
    }
    const title: string = MessageContent.readString(content, 'title');
    const users: UserStore = UserStore.getInstance();
    if (type === 'messageBasicGroupChatCreate') {
      return title.length > 0 ? `群组「${title}」已创建` : '群组已创建';
    }
    if (type === 'messageSupergroupChatCreate') {
      return title.length > 0 ? `「${title}」已创建` : '群组已创建';
    }
    if (type === 'messageChatChangeTitle') {
      return title.length > 0 ? `群组名称已改为「${title}」` : '群组名称已修改';
    }
    if (type === 'messageChatChangePhoto') {
      return '群组头像已更新';
    }
    if (type === 'messageChatDeletePhoto') {
      return '群组头像已移除';
    }
    if (type === 'messageChatAddMembers') {
      const ids: Array<number> = MessageContent.numberArrayOf(content, 'member_user_ids');
      if (ids.length === 1) {
        return `${users.displayName(ids[0])} 加入了群组`;
      }
      if (ids.length > 1) {
        return `${users.displayName(ids[0])} 等 ${ids.length} 人加入了群组`;
      }
      return '成员加入了群组';
    }
    if (type === 'messageChatJoinByLink') {
      return '通过邀请链接加入';
    }
    if (type === 'messageChatJoinByRequest') {
      return '通过申请加入';
    }
    if (type === 'messageChatDeleteMember') {
      const userId: number = MessageContent.readNumber(content, 'user_id');
      return userId !== 0 ? `${users.displayName(userId)} 离开了群组` : '成员离开了群组';
    }
    if (type === 'messageChatUpgradeTo' || type === 'messageChatUpgradeFrom') {
      return '群组已升级为超级群组';
    }
    if (type === 'messagePinMessage') {
      return '已置顶一条消息';
    }
    if (type === 'messageChatSetMessageAutoDeleteTime') {
      const secs: number = MessageContent.readNumber(content, 'message_auto_delete_time');
      if (secs <= 0) {
        return '已关闭自动删除消息';
      }
      return secs >= 86400 ? '已开启自动删除消息（1 天）' : '已开启自动删除消息';
    }
    if (type === 'messageChatSetTheme') {
      const name: string = MessageContent.readString(content, 'theme_name');
      return name.length > 0 ? `聊天主题已改为「${name}」` : '聊天主题已恢复默认';
    }
    if (type === 'messageContactRegistered') {
      return '联系人已加入 Telegram';
    }
    if (type === 'messageCustomServiceAction') {
      const text: string = MessageContent.readString(content, 'text');
      return text.length > 0 ? text : '服务消息';
    }
    if (type === 'messageScreenshotTaken') {
      return '截图已创建';
    }
    if (type === 'messageChatHasProtectedContentDisable') {
      return '已关闭禁止保存内容';
    }
    if (type === 'messageChatHasProtectedContentEnable') {
      return '已开启禁止保存内容';
    }
    if (type === 'messageExpiredPhoto' || type === 'messageExpiredVideo' ||
      type === 'messageExpiredVideoNote' || type === 'messageExpiredVoiceNote') {
      return '消息已过期';
    }
    return '服务消息';
  }

  private static numberArrayOf(content: Record<string, Object>, key: string): Array<number> {
    const arrObj: Object | undefined = content[key];
    const out: Array<number> = [];
    if (Array.isArray(arrObj)) {
      const arr: Array<Object> = arrObj as Array<Object>;
      for (let i = 0; i < arr.length; i++) {
        const v: Object = arr[i];
        if (typeof v === 'number') {
          out.push(v as number);
        }
      }
    }
    return out;
  }

  /**
   * messageUnsupported：TDLib 无法解析的内容（收到的未知类型消息，或**发送失败后被服务端
   * 降级的消息**——圆形视频发送失败实测就变成这个）。字段全空，类型信息不可恢复，
   * 只能按「不支持的消息」形态渲染，不能假装知道原类型。
   */
  static isUnsupported(content: Record<string, Object> | null): boolean {
    if (content === null) {
      return false;
    }
    return content[TdField.TYPE] === 'messageUnsupported';
  }

  static mediaKindOf(content: Record<string, Object> | null): string {
    if (content === null) {
      return MediaKind.NONE;
    }
    const typeObj: Object | undefined = content[TdField.TYPE];
    const type: string = typeof typeObj === 'string' ? typeObj : '';
    switch (type) {
      case TdMessageContent.PHOTO:
        return MediaKind.PHOTO;
      case TdMessageContent.VIDEO:
      case TdMessageContent.VIDEO_NOTE:
        return MediaKind.VIDEO;
      case TdMessageContent.DOCUMENT:
        return MediaKind.DOCUMENT;
      case TdMessageContent.VOICE_NOTE:
        return MediaKind.VOICE;
      case TdMessageContent.ANIMATION:
        return MediaKind.ANIMATION;
      case TdMessageContent.STICKER:
        return MediaKind.STICKER;
      case TdMessageContent.AUDIO:
        return MediaKind.AUDIO;
      default:
        return MediaKind.NONE;
    }
  }

  /** messagePhoto → 图片信息（选中尺寸 + minithumbnail）；非 photo 或无可用尺寸返回 null */
  static extractPhoto(content: Record<string, Object>): PhotoInfo | null {
    const photo: Record<string, Object> | null = MessageContent.asRecord(content[TdField.PHOTO]);
    if (photo === null) {
      return null;
    }
    const info: PhotoInfo = new PhotoInfo();
    info.miniData = MessageContent.miniDataOf(photo[TdField.MINITHUMBNAIL]);
    const sizesObj: Object | undefined = photo[TdField.SIZES];
    if (!Array.isArray(sizesObj)) {
      // 无 sizes 数组：只剩 minithumbnail 也可先占位展示
      return info.miniData.length === 0 ? null : info;
    }
    const sizes: Array<Object> = sizesObj as Array<Object>;
    let best: PhotoSizeInfo | null = null;
    let smallest: PhotoSizeInfo | null = null;
    for (const item of sizes) {
      const size: Record<string, Object> | null = MessageContent.asRecord(item);
      if (size === null) {
        continue;
      }
      const file: Record<string, Object> | null = MessageContent.asRecord(size[TdField.PHOTO]);
      const fileId: number = file === null ? 0 : MessageContent.readNumber(file, TdField.ID);
      if (fileId === 0) {
        continue; // 空占位 size（width=0 的 "t" 档）防御跳过
      }
      const candidate: PhotoSizeInfo = new PhotoSizeInfo();
      candidate.fileId = fileId;
      candidate.width = MessageContent.readNumber(size, TdField.WIDTH);
      candidate.height = MessageContent.readNumber(size, TdField.HEIGHT);
      candidate.file = file;
      if (smallest === null || candidate.width < smallest.width) {
        smallest = candidate;
      }
      // 选宽 ≤1080 中最大的一档；全部超宽时回退最小档（保证可显示）
      if (candidate.width <= MessageContent.PHOTO_MAX_WIDTH &&
        (best === null || candidate.width > best.width)) {
        best = candidate;
      }
    }
    info.selected = best !== null ? best : smallest;
    return info;
  }

  /** messageVideo / messageVideoNote → 视频信息；非视频或 file id 缺失返回 null */
  static extractVideo(content: Record<string, Object>): VideoInfo | null {
    const video: Record<string, Object> | null = MessageContent.asRecord(content[TdField.VIDEO]);
    if (video === null) {
      const note: Record<string, Object> | null = MessageContent.asRecord(content[TdField.VIDEO_NOTE]);
      if (note === null) {
        return null;
      }
      return MessageContent.videoInfoOf(note);
    }
    return MessageContent.videoInfoOf(video);
  }

  private static videoInfoOf(video: Record<string, Object>): VideoInfo | null {
    const videoFile: Record<string, Object> | null = MessageContent.asRecord(video[TdField.VIDEO]);
    if (videoFile === null) {
      return null;
    }
    const info: VideoInfo = new VideoInfo();
    info.fileId = MessageContent.readNumber(videoFile, TdField.ID);
    if (info.fileId === 0) {
      return null;
    }
    info.videoFile = videoFile;
    info.fileName = MessageContent.readString(video, TdField.FILE_NAME);
    info.mimeType = MessageContent.readString(video, TdField.MIME_TYPE);
    info.durationSeconds = MessageContent.readNumber(video, TdField.DURATION);
    info.width = MessageContent.readNumber(video, TdField.WIDTH);
    info.height = MessageContent.readNumber(video, TdField.HEIGHT);
    info.miniData = MessageContent.miniDataOf(video[TdField.MINITHUMBNAIL]);
    const thumb: Record<string, Object> | null = MessageContent.asRecord(video[TdField.THUMBNAIL]);
    if (thumb !== null) {
      const thumbFile: Record<string, Object> | null = MessageContent.asRecord(thumb[TdField.FILE]);
      if (thumbFile !== null) {
        info.thumbFile = thumbFile;
        info.thumbFileId = MessageContent.readNumber(thumbFile, TdField.ID);
        info.thumbWidth = MessageContent.readNumber(thumb, TdField.WIDTH);
        info.thumbHeight = MessageContent.readNumber(thumb, TdField.HEIGHT);
      }
    }
    return info;
  }

  /** messageDocument → 文件信息；缺 file 返回 null */
  static extractDocument(content: Record<string, Object>): DocumentInfo | null {
    const document: Record<string, Object> | null = MessageContent.asRecord(content[TdField.DOCUMENT]);
    if (document === null) {
      return null;
    }
    const docFile: Record<string, Object> | null = MessageContent.asRecord(document[TdField.DOCUMENT]);
    if (docFile === null) {
      return null;
    }
    const info: DocumentInfo = new DocumentInfo();
    info.fileId = MessageContent.readNumber(docFile, TdField.ID);
    if (info.fileId === 0) {
      return null;
    }
    info.docFile = docFile;
    info.fileName = MessageContent.readString(document, TdField.FILE_NAME);
    info.mimeType = MessageContent.readString(document, TdField.MIME_TYPE);
    const exact: number = MessageContent.readNumber(docFile, TdField.SIZE);
    const expected: number = MessageContent.readNumber(docFile, TdField.EXPECTED_SIZE);
    info.sizeBytes = exact > 0 ? exact : expected;
    return info;
  }

  /** messageVoiceNote → 时长（无 voice_note 返回 null） */
  static extractVoice(content: Record<string, Object>): VoiceInfo | null {
    const note: Record<string, Object> | null = MessageContent.asRecord(content[TdField.VOICE_NOTE]);
    if (note === null) {
      return null;
    }
    const info: VoiceInfo = new VoiceInfo();
    info.durationSeconds = MessageContent.readNumber(note, TdField.DURATION);
    info.waveform = MessageContent.readString(note, TdField.WAVEFORM);
    info.isListened = content[TdField.IS_LISTENED] === true || content[TdField.IS_LISTENED] === undefined;
    info.voiceFile = MessageContent.asRecord(note[TdField.VOICE]);
    if (info.voiceFile !== null) {
      info.voiceFileId = MessageContent.readNumber(info.voiceFile, TdField.ID);
    }
    MessageContent.fillTranscript(info, note['speech_recognition_result']);
    return info;
  }

  /** F13：把 speechRecognitionResultXxx 投影成 transcriptState/transcript */
  private static fillTranscript(info: VoiceInfo, raw: Object | undefined): void {
    const result: Record<string, Object> | null = MessageContent.asRecord(raw);
    if (result === null) {
      return;
    }
    const type: string = MessageContent.readString(result, TdField.TYPE);
    if (type === 'speechRecognitionResultPending') {
      info.transcriptState = 'pending';
      info.transcript = MessageContent.readString(result, 'partial_text');
    } else if (type === 'speechRecognitionResultText') {
      info.transcriptState = 'text';
      info.transcript = MessageContent.readString(result, TdField.TEXT);
    } else if (type === 'speechRecognitionResultError') {
      info.transcriptState = 'error';
      info.transcript = '';
    }
  }

  /** messageAudio → 音频信息（M6-6；audio.audio file 供下载种子） */
  static extractAudio(content: Record<string, Object>): AudioInfo | null {
    const audio: Record<string, Object> | null = MessageContent.asRecord(content[TdField.AUDIO]);
    if (audio === null) {
      return null;
    }
    const info: AudioInfo = new AudioInfo();
    info.durationSeconds = MessageContent.readNumber(audio, TdField.DURATION);
    info.title = MessageContent.readString(audio, TdField.TITLE);
    info.performer = MessageContent.readString(audio, TdField.PERFORMER);
    info.fileName = MessageContent.readString(audio, TdField.FILE_NAME);
    info.audioFile = MessageContent.asRecord(audio[TdField.AUDIO]);
    if (info.audioFile !== null) {
      info.audioFileId = MessageContent.readNumber(info.audioFile, TdField.ID);
    }
    return info;
  }

  /** messageAnimation → 基本信息（M5 占位 / M6-7 GIF 直渲与播放扩展） */
  static extractAnimation(content: Record<string, Object>): AnimationInfo | null {
    const animation: Record<string, Object> | null = MessageContent.asRecord(content[TdField.ANIMATION]);
    if (animation === null) {
      return null;
    }
    const info: AnimationInfo = new AnimationInfo();
    info.fileName = MessageContent.readString(animation, TdField.FILE_NAME);
    info.width = MessageContent.readNumber(animation, TdField.WIDTH);
    info.height = MessageContent.readNumber(animation, TdField.HEIGHT);
    info.mimeType = MessageContent.readString(animation, TdField.MIME_TYPE);
    const mini: Record<string, Object> | null = MessageContent.asRecord(animation[TdField.MINITHUMBNAIL]);
    if (mini !== null) {
      info.miniData = MessageContent.readString(mini, TdField.DATA);
    }
    const thumb: Record<string, Object> | null = MessageContent.asRecord(animation[TdField.THUMBNAIL]);
    if (thumb !== null) {
      info.thumbFile = MessageContent.asRecord(thumb[TdField.FILE]);
      if (info.thumbFile !== null) {
        info.thumbFileId = MessageContent.readNumber(info.thumbFile, TdField.ID);
      }
    }
    info.animFile = MessageContent.asRecord(animation[TdField.ANIMATION]);
    if (info.animFile !== null) {
      info.animFileId = MessageContent.readNumber(info.animFile, TdField.ID);
    }
    return info;
  }

  /** messageSticker → 贴纸信息（M6-7） */
  static extractSticker(content: Record<string, Object>): StickerInfo | null {
    const sticker: Record<string, Object> | null = MessageContent.asRecord(content[TdField.STICKER]);
    if (sticker === null) {
      return null;
    }
    const info: StickerInfo = new StickerInfo();
    info.width = MessageContent.readNumber(sticker, TdField.WIDTH);
    info.height = MessageContent.readNumber(sticker, TdField.HEIGHT);
    info.emoji = MessageContent.readString(sticker, TdField.EMOJI);
    const format: Record<string, Object> | null = MessageContent.asRecord(sticker[TdField.FORMAT]);
    if (format !== null) {
      const typeObj: Object | undefined = format[TdField.TYPE];
      info.formatType = typeof typeObj === 'string' ? typeObj : '';
    }
    info.stickerFile = MessageContent.asRecord(sticker[TdField.STICKER]);
    if (info.stickerFile !== null) {
      info.stickerFileId = MessageContent.readNumber(info.stickerFile, TdField.ID);
    }
    const thumb: Record<string, Object> | null = MessageContent.asRecord(sticker[TdField.THUMBNAIL]);
    if (thumb !== null) {
      info.thumbFile = MessageContent.asRecord(thumb[TdField.FILE]);
      if (info.thumbFile !== null) {
        info.thumbFileId = MessageContent.readNumber(info.thumbFile, TdField.ID);
      }
    }
    return info;
  }

  /** photo/video/document 的 caption 纯文本（formattedText.text；无则空串） */
  static extractCaption(content: Record<string, Object>): string {
    const formatted: Record<string, Object> | null = MessageContent.asRecord(content[TdField.CAPTION]);
    if (formatted === null) {
      return '';
    }
    return MessageContent.readString(formatted, TdField.TEXT);
  }

  /**
   * 消息单行预览（会话列表行 / 本地通知正文共用，M3-notifications 下沉至 core）：
   * messageText → 压空白单行；媒体类型给中文占位文案；未知类型回退 [消息]。
   * 截断由调用方按展示位宽自定（通知 80 字 / 列表行 maxLines+ellipsis）。
   */
  static previewTextOf(message: Record<string, Object>): string {
    const content: Record<string, Object> | null = MessageContent.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return '';
    }
    const typeObj: Object | undefined = content[TdField.TYPE];
    const type: string = typeof typeObj === 'string' ? typeObj : '';
    if (type === TdMessageContent.TEXT) {
      const formatted: Record<string, Object> | null = MessageContent.asRecord(content[TdField.TEXT]);
      if (formatted === null) {
        return '';
      }
      // 多行文本压成单行预览
      return MessageContent.readString(formatted, TdField.TEXT).replace(/\s+/g, ' ').trim();
    }
    if (type === TdMessageContent.LOCATION || type === TdMessageContent.VENUE) {
      const place: LocationModel | null = MessageContent.locationOf(message);
      if (place !== null) {
        const title: string = place.titleText();
        return place.hasVenue && title.length > 0 ? `[位置] ${title}` : '[位置]';
      }
      return '[位置]';
    }
    if (type === TdMessageContent.CONTACT) {
      const person: ContactModel | null = MessageContent.contactOf(message);
      if (person !== null) {
        return `[联系人] ${person.displayName()}`;
      }
      return '[联系人]';
    }
    if (type === TdMessageContent.POLL) {
      // F05：投票预览显示问题文本（官方同为 question）；问题为空才回退占位
      const poll: PollModel | null = MessageContent.pollOf(message);
      if (poll !== null && poll.question.length > 0) {
        return poll.question.replace(/\s+/g, ' ').trim();
      }
      return '[投票]';
    }
    return MessageContent.contentPlaceholderOf(type);
  }

  /**
   * 媒体预览占位（搜索命中/气泡兜底共用）：以 contentPlaceholderOf 为唯一文案源，
   * detail 非空时语音/音频追加时长、贴纸直接用作占位（emoji）。
   */
  static mediaPlaceholderOf(kind: string, detail: string): string {
    let type: string = '';
    switch (kind) {
      case MediaKind.PHOTO:
        type = TdMessageContent.PHOTO;
        break;
      case MediaKind.VIDEO:
        type = TdMessageContent.VIDEO;
        break;
      case MediaKind.DOCUMENT:
        type = TdMessageContent.DOCUMENT;
        break;
      case MediaKind.VOICE:
        type = TdMessageContent.VOICE_NOTE;
        break;
      case MediaKind.AUDIO:
        type = TdMessageContent.AUDIO;
        break;
      case MediaKind.ANIMATION:
        type = TdMessageContent.ANIMATION;
        break;
      case MediaKind.STICKER:
        type = TdMessageContent.STICKER;
        break;
      default:
        return MessageContent.contentPlaceholderOf('');
    }
    if (type === TdMessageContent.STICKER) {
      return detail.length > 0 ? detail : MessageContent.contentPlaceholderOf(type);
    }
    const base: string = MessageContent.contentPlaceholderOf(type);
    return detail.length > 0 ? `${base} ${detail}` : base;
  }

  /** 媒体/特殊内容类型的预览占位文案（未知新类型回退 [消息]） */
  static contentPlaceholderOf(type: string): string {
    switch (type) {
      case TdMessageContent.PHOTO:
        return '[图片]';
      case TdMessageContent.VIDEO:
      case TdMessageContent.VIDEO_NOTE:
        return '[视频]';
      case TdMessageContent.DOCUMENT:
        return '[文件]';
      case TdMessageContent.VOICE_NOTE:
        return '[语音]';
      case TdMessageContent.ANIMATION:
        return '[动画]';
      case TdMessageContent.STICKER:
        return '[贴纸]';
      case TdMessageContent.AUDIO:
        return '[音频]';
      case TdMessageContent.LOCATION:
        return '[位置]';
      case TdMessageContent.CONTACT:
        return '[联系人]';
      case TdMessageContent.POLL:
        return '[投票]';
      // 注：有 question 时由 previewOf 直接返回问题文本（见 pollQuestionOf）
      case TdMessageContent.CALL:
        return '[通话]';
      default:
        return '[消息]';
    }
  }

  // ---------------- 回复引用（M6-2） ----------------

  /** message.reply_to → ReplyRef；非 messageReplyToMessage（story 回复等）或字段缺失返回 null */
  static replyRefOf(message: Record<string, Object>): ReplyRef | null {
    const replyTo: Record<string, Object> | null = MessageContent.asRecord(message[TdField.REPLY_TO]);
    if (replyTo === null) {
      return null;
    }
    const typeObj: Object | undefined = replyTo[TdField.TYPE];
    if (typeObj !== TdType.MESSAGE_REPLY_TO_MESSAGE) {
      return null;
    }
    const ref: ReplyRef = new ReplyRef();
    ref.chatId = MessageContent.readNumber(replyTo, TdField.CHAT_ID);
    ref.messageId = MessageContent.readNumber(replyTo, TdField.MESSAGE_ID);
    if (ref.messageId === 0) {
      return null;
    }
    ref.origin = MessageContent.asRecord(replyTo[TdField.ORIGIN]);
    ref.content = MessageContent.asRecord(replyTo[TdField.CONTENT]);
    return ref;
  }

  /**
   * 跨会话回复的 origin 显示名：hiddenUser.sender_name > channel/chat 的会话标题 >
   * user（M6-4 UserStore 前不可解析，降级 fallback）。
   */
  static originNameOf(origin: Record<string, Object> | null, fallback: string): string {
    if (origin === null) {
      return fallback;
    }
    const typeObj: Object | undefined = origin[TdField.TYPE];
    const type: string = typeof typeObj === 'string' ? typeObj : '';
    if (type === TdType.MESSAGE_ORIGIN_HIDDEN_USER) {
      const name: string = MessageContent.readString(origin, TdField.SENDER_NAME);
      return name.length > 0 ? name : fallback;
    }
    if (type === TdType.MESSAGE_ORIGIN_CHANNEL || type === TdType.MESSAGE_ORIGIN_CHAT) {
      const title: string = ChatListStore.getInstance().getTitle(MessageContent.readNumber(origin, TdField.CHAT_ID));
      return title.length > 0 ? title : fallback;
    }
    return fallback;
  }

  // ---------------- 编辑与转发来源（M6-3） ----------------

  /** 是否转发消息（forward_info 存在即渲染「转发的消息」标签，与名称可解析性无关——PR15 审计 P1-2） */
  static isForwarded(message: Record<string, Object>): boolean {
    return MessageContent.asRecord(message[TdField.FORWARD_INFO]) !== null;
  }

  /** 转发来源名（message.forward_info.origin；非转发或名称不可解析返回空串——标签仍显示，仅无冒号名） */
  static forwardFromNameOf(message: Record<string, Object>): string {
    const info: Record<string, Object> | null = MessageContent.asRecord(message[TdField.FORWARD_INFO]);
    if (info === null) {
      return '';
    }
    return MessageContent.originNameOf(MessageContent.asRecord(info[TdField.ORIGIN]), '');
  }

  /** 媒体 content 的 show_caption_above_media 透传（editMessageCaption 必填；缺失按 false） */
  static showCaptionAboveOf(content: Record<string, Object> | null): boolean {
    if (content === null) {
      return false;
    }
    return content[TdField.SHOW_CAPTION_ABOVE_MEDIA] === true;
  }

  /** MessageContent 对象（非 message）的单行预览：包装为 message 形状复用 previewTextOf */
  static previewOfContent(content: Record<string, Object> | null): string {
    if (content === null) {
      return '';
    }
    const wrapper: Record<string, Object> = {};
    wrapper[TdField.CONTENT] = content;
    return MessageContent.previewTextOf(wrapper);
  }

  /** 字节数格式化（自写）：B / KB / MB / GB，保留 1 位小数（≥100 整数位足够时省小数） */
  static formatBytes(bytes: number): string {
    if (!Number.isFinite(bytes) || bytes <= 0) {
      return '';
    }
    const UNITS: Array<string> = ['B', 'KB', 'MB', 'GB'];
    let value: number = bytes;
    let unitIndex: number = 0;
    while (value >= 1024 && unitIndex < UNITS.length - 1) {
      value /= 1024;
      unitIndex += 1;
    }
    const text: string = value >= 100 || unitIndex === 0 ? `${Math.round(value)}` : value.toFixed(1);
    return `${text} ${UNITS[unitIndex]}`;
  }

  /** 秒 → m:ss / h:mm:ss */
  static formatDuration(seconds: number): string {
    if (!Number.isFinite(seconds) || seconds < 0) {
      return '';
    }
    const total: number = Math.round(seconds);
    const hours: number = Math.floor(total / 3600);
    const minutes: number = Math.floor((total % 3600) / 60);
    const secs: number = total % 60;
    const two: string = secs < 10 ? `0${secs}` : `${secs}`;
    if (hours > 0) {
      const shortMinutes: string = minutes < 10 ? `0${minutes}` : `${minutes}`;
      return `${hours}:${shortMinutes}:${two}`;
    }
    return `${minutes}:${two}`;
  }

  private static miniDataOf(mini: Object | undefined): string {
    const record: Record<string, Object> | null = MessageContent.asRecord(mini);
    if (record === null) {
      return '';
    }
    return MessageContent.readString(record, TdField.DATA);
  }

  private static readNumber(source: Record<string, Object>, field: string): number {
    const value: Object | undefined = source[field];
    if (typeof value === 'number' && Number.isFinite(value)) {
      return value;
    }
    return 0;
  }

  private static readString(source: Record<string, Object>, field: string): string {
    const value: Object | undefined = source[field];
    return typeof value === 'string' ? value : '';
  }

  // ---------------- 投票（F05） ----------------

  /**
   * messagePoll 内容 → PollModel；非投票内容返回 null。
   * 字段口径：1.8.63 poll{id, question, options, total_voter_count, is_anonymous,
   * type{pollTypeRegular|pollTypeQuiz, correct_option_id}, is_closed, allows_multiple_answers?}
   * 注：1.8.63 schema 的多选标记在 poll.type.allows_multiple_answers（pollTypeRegular 内），
   * 这里两处都读，取到即用。
   */
  static pollOf(message: Record<string, Object>): PollModel | null {
    const content: Record<string, Object> | null = MessageContent.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return null;
    }
    const poll: Record<string, Object> | null = MessageContent.asRecord(content['poll']);
    if (poll === null) {
      return null;
    }
    const model: PollModel = new PollModel();
    model.pollId = MessageContent.readIdText(poll, TdField.ID);
    model.question = MessageContent.formattedTextOf(poll[TdField.QUESTION]);
    model.totalVoters = MessageContent.readNumber(poll, TdField.TOTAL_VOTER_COUNT);
    model.isClosed = MessageContent.readBool(poll, TdField.IS_CLOSED);
    const anonymous: Object | undefined = poll[TdField.IS_ANONYMOUS];
    model.isAnonymous = typeof anonymous === 'boolean' ? anonymous as boolean : true;
    model.allowsMultiple = MessageContent.readBool(poll, TdField.ALLOWS_MULTIPLE_ANSWERS);
    model.allowsRevoting = MessageContent.readBool(poll, TdField.ALLOWS_REVOTING);
    model.explanation = MessageContent.formattedTextOf(poll[TdField.EXPLANATION]);

    // 注意：poll 的类型对象在字段 'type' 下（poll[TdField.TYPE] 是 '@type' = 'poll'，不是它）
    const type: Record<string, Object> | null = MessageContent.asRecord(poll[TdField.POLL_TYPE_FIELD]);
    if (type !== null) {
      model.isQuiz = MessageContent.readString(type, TdField.TYPE) === TdType.POLL_TYPE_QUIZ;
      if (!model.allowsMultiple) {
        model.allowsMultiple = MessageContent.readBool(type, TdField.ALLOWS_MULTIPLE_ANSWERS);
      }
      const rawCorrect: Object | undefined = type[TdField.CORRECT_OPTION_ID];
      model.correctIndex = (typeof rawCorrect === 'number' && (rawCorrect as number) >= 0)
        ? (rawCorrect as number) : -1;
    }

    const rawOptions: Object | undefined = poll[TdField.OPTIONS];
    if (Array.isArray(rawOptions)) {
      const options: Array<PollOptionModel> = [];
      for (const rawOption of rawOptions as Array<Object>) {
        const option: Record<string, Object> | null = MessageContent.asRecord(rawOption);
        if (option === null) {
          continue;
        }
        const item: PollOptionModel = new PollOptionModel();
        item.text = MessageContent.formattedTextOf(option[TdField.TEXT]);
        item.voterCount = MessageContent.readNumber(option, TdField.VOTER_COUNT);
        item.chosen = MessageContent.readBool(option, TdField.IS_CHOSEN);
        item.beingChosen = MessageContent.readBool(option, TdField.IS_BEING_CHOSEN);
        options.push(item);
      }
      model.options = options;
    }
    return finalizePoll(model);
  }

  // ---------------- 网页预览（F07） ----------------

  /**
   * content.web_page → WebPageModel；无预览返回 null。
   * 1.8.63：photo{small:file, big:file?}；has_large_media/show_large_media 决定大图布局。
   */
  static webPageOf(message: Record<string, Object>): WebPageModel | null {
    const content: Record<string, Object> | null = MessageContent.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return null;
    }
    // 1.8.63 字段名 link_preview；兼容旧版 web_page
    let page: Record<string, Object> | null = MessageContent.asRecord(content[TdField.LINK_PREVIEW]);
    if (page === null) {
      page = MessageContent.asRecord(content[TdField.WEB_PAGE]);
    }
    if (page === null) {
      return null;
    }
    const model: WebPageModel = new WebPageModel();
    model.url = MessageContent.readString(page, TdField.URL);
    model.displayUrl = MessageContent.readString(page, TdField.DISPLAY_URL);
    model.siteName = MessageContent.readString(page, TdField.SITE_NAME);
    model.title = MessageContent.readString(page, TdField.TITLE);
    model.description = MessageContent.formattedTextOf(page[TdField.DESCRIPTION]);
    model.hasLargeMedia = MessageContent.readBool(page, TdField.HAS_LARGE_MEDIA);
    model.showLargeMedia = MessageContent.readBool(page, TdField.SHOW_LARGE_MEDIA);

    // type{@type, photo:{sizes:[{type:"m"/"x"/"y", photo:file{id}, width, height}]}}
    const typeObj: Record<string, Object> | null = MessageContent.asRecord(page[TdField.POLL_TYPE_FIELD]);
    if (typeObj !== null) {
      model.pageType = MessageContent.readString(typeObj, TdField.TYPE);
      const photo: Record<string, Object> | null = MessageContent.asRecord(typeObj[TdField.PHOTO]);
      if (photo !== null) {
        MessageContent.pickPreviewSizes(model, photo);
      }
    }
    if (model.url.length === 0 && !model.hasText() && model.thumbFileId === 0) {
      return null;
    }
    return model;
  }

  /**
   * 从 linkPreview 的 photo.sizes 选档：
   * - 缩略图：优先 "m" 档，退化为最小档
   * - 大图：优先 "y"，其次 "x"，再次最大档
   */
  private static pickPreviewSizes(model: WebPageModel, photo: Record<string, Object>): void {
    const rawSizes: Object | undefined = photo[TdField.SIZES];
    if (!Array.isArray(rawSizes)) {
      return;
    }
    let smallestId: number = 0;
    let smallestArea: number = 0;
    let biggestId: number = 0;
    let biggestArea: number = 0;
    for (const rawSize of rawSizes as Array<Object>) {
      const size: Record<string, Object> | null = MessageContent.asRecord(rawSize);
      if (size === null) {
        continue;
      }
      const file: Record<string, Object> | null = MessageContent.asRecord(size[TdField.PHOTO]);
      if (file === null) {
        continue;
      }
      const fileId: number = MessageContent.readNumber(file, TdField.ID);
      if (fileId === 0) {
        continue;
      }
      const width: number = MessageContent.readNumber(size, TdField.WIDTH);
      const height: number = MessageContent.readNumber(size, TdField.HEIGHT);
      const kind: string = MessageContent.readString(size, TdField.POLL_TYPE_FIELD);
      const area: number = width * height;
      if (kind === 'm') {
        model.thumbFileId = fileId;
        model.thumbWidth = width;
        model.thumbHeight = height;
      }
      if (smallestId === 0 || area < smallestArea) {
        smallestId = fileId;
        smallestArea = area;
      }
      if (kind === 'y' || (kind === 'x' && model.bigFileId === 0)) {
        model.bigFileId = fileId;
        model.bigWidth = width;
        model.bigHeight = height;
      }
      if (area > biggestArea) {
        biggestId = fileId;
        biggestArea = area;
        if (model.bigFileId === 0) {
          model.bigFileId = fileId;
          model.bigWidth = width;
          model.bigHeight = height;
        }
      }
    }
    if (model.bigFileId === 0) {
      model.bigFileId = biggestId;
    }
    if (model.thumbFileId === 0) {
      model.thumbFileId = smallestId;
    }
  }

  /** message.media_album_id → 字符串（'0'/'' = 不属于相册） */
  static albumIdOf(message: Record<string, Object>): string {
    const id: string = MessageContent.readIdText(message, TdField.MEDIA_ALBUM_ID);
    return id === '0' ? '' : id;
  }

  /** int64 标识字段原文（tdjson 对超大值输出字符串，小值为 number；统一转字符串保留精度） */
  private static readIdText(source: Record<string, Object>, field: string): string {
    const value: Object | undefined = source[field];
    if (typeof value === 'string') {
      return value as string;
    }
    if (typeof value === 'number') {
      return `${value as number}`;
    }
    return '';
  }

  // ---------------- 位置 / 联系人（F06） ----------------

  /** messageLocation → LocationModel（无 venue 时为纯坐标）；非位置消息返回 null */
  static locationOf(message: Record<string, Object>): LocationModel | null {
    const content: Record<string, Object> | null = MessageContent.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return null;
    }
    const type: string = MessageContent.readString(content, TdField.TYPE);
    const isVenue: boolean = type === TdMessageContent.VENUE;
    if (!isVenue && type !== TdMessageContent.LOCATION) {
      return null;
    }
    const model: LocationModel = new LocationModel();
    if (isVenue) {
      // messageVenue.venue{location, title, address, provider, id, type}
      const venue: Record<string, Object> | null = MessageContent.asRecord(content[TdField.VENUE_FIELD]);
      if (venue === null) {
        return null;
      }
      const location: Record<string, Object> | null = MessageContent.asRecord(venue[TdField.LOCATION_FIELD]);
      if (location !== null) {
        model.latitude = MessageContent.readNumber(location, TdField.LATITUDE);
        model.longitude = MessageContent.readNumber(location, TdField.LONGITUDE);
      }
      model.hasVenue = true;
      model.venueTitle = MessageContent.readString(venue, TdField.TITLE);
      model.venueAddress = MessageContent.readString(venue, TdField.ADDRESS);
      model.venueProvider = MessageContent.readString(venue, TdField.PROVIDER);
    } else {
      // messageLocation.location{latitude,longitude,horizontal_accuracy,heading}（直接字段，不套 venue）
      const location: Record<string, Object> | null = MessageContent.asRecord(content[TdField.LOCATION_FIELD]);
      if (location === null) {
        return null;
      }
      model.latitude = MessageContent.readNumber(location, TdField.LATITUDE);
      model.longitude = MessageContent.readNumber(location, TdField.LONGITUDE);
      model.livePeriod = MessageContent.readNumber(content, TdField.LIVE_PERIOD);
      model.expiresIn = MessageContent.readNumber(content, TdField.EXPIRES_IN);
    }
    return model;
  }

  /** messageContact → ContactModel；非联系人消息返回 null */
  static contactOf(message: Record<string, Object>): ContactModel | null {
    const content: Record<string, Object> | null = MessageContent.asRecord(message[TdField.CONTENT]);
    if (content === null) {
      return null;
    }
    if (MessageContent.readString(content, TdField.TYPE) !== TdMessageContent.CONTACT) {
      return null;
    }
    const contact: Record<string, Object> | null = MessageContent.asRecord(content[TdField.CONTACT_FIELD]);
    if (contact === null) {
      return null;
    }
    const model: ContactModel = new ContactModel();
    model.phoneNumber = MessageContent.readString(contact, TdField.PHONE_NUMBER);
    model.firstName = MessageContent.readString(contact, TdField.FIRST_NAME);
    model.lastName = MessageContent.readString(contact, TdField.LAST_NAME);
    model.vcard = MessageContent.readString(contact, TdField.VCARD);
    const userId: Object | undefined = contact[TdField.USER_ID];
    model.userId = typeof userId === 'number' ? userId as number : 0;
    return model;
  }

  /** 文本字段两态：formattedText 对象（1.8.63 poll.question/option.text/explanation）或纯字符串 */
  private static formattedTextOf(value: Object | undefined): string {
    if (typeof value === 'string') {
      return value as string;
    }
    const formatted: Record<string, Object> | null = MessageContent.asRecord(value);
    if (formatted === null) {
      return '';
    }
    return MessageContent.readString(formatted, TdField.TEXT);
  }

  private static readBool(source: Record<string, Object>, field: string): boolean {
    const value: Object | undefined = source[field];
    return typeof value === 'boolean' ? value as boolean : false;
  }

  /** 供 VideoNoteModel 复用（同文件外置模型的只读投影） */
  static asRecordPublic(value: Object | undefined): Record<string, Object> | null {
    return MessageContent.asRecord(value);
  }

  static readNumberPublic(source: Record<string, Object>, field: string): number {
    return MessageContent.readNumber(source, field);
  }

  static miniDataOfPublic(mini: Object | undefined): string {
    return MessageContent.miniDataOf(mini);
  }

  /** message.content 是否为圆形视频（video_note） */
  static isVideoNote(content: Record<string, Object>): boolean {
    const note: Record<string, Object> | null = MessageContent.asRecord(content[TdField.VIDEO_NOTE]);
    return note !== null;
  }

  private static asRecord(value: Object | undefined): Record<string, Object> | null {
    if (typeof value === 'object' && value !== null && !Array.isArray(value)) {
      return value as Record<string, Object>;
    }
    return null;
  }
}
