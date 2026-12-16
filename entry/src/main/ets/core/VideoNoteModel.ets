/**
 * 圆形视频（video note）模型（F09）。
 *
 * TDLib 1.8.63：`messageVideoNote { video_note: { duration, waveform, length, minithumbnail,
 *   thumbnail: { file }, video: { id, duration, dimensions, minithumbnail, thumbnail: { file } } } }`
 * 官方渲染为圆形气泡（视频按圆裁剪，点击播放，播放时外圈环形进度）。
 *
 * 本项目裁剪版：圆形封面 + 居中播放钮 + 时长角标，点击拉起全屏播放器
 * （官方为圆形内联播放，见 docs/todo/F09-video-note.md §5 偏差）。
 */
import { MessageContent } from './MessageContent';
import { TdField } from './TdConstants';

export class VideoNoteModel {
  /** 视频本体 file id */
  fileId: number = 0;
  /** 封面 thumbnail file id（video.thumbnail，退化 note.thumbnail） */
  thumbFileId: number = 0;
  /** 封面 minithumbnail（data URI） */
  mini: string = '';
  /** 时长文本（如 0:12） */
  durationText: string = '';
  /** 官方「length」：圆形直径（像素，通常 240 或 384），仅作参考 */
  length: number = 0;
  /** 视频本体宽度（无封面时兜底） */
  width: number = 0;
  height: number = 0;

  /** message.content → 圆形视频模型；非 video_note 返回 null */
  static of(content: Record<string, Object>): VideoNoteModel | null {
    const note: Record<string, Object> | null = MessageContent.asRecordPublic(content[TdField.VIDEO_NOTE]);
    if (note === null) {
      return null;
    }
    const video: Record<string, Object> | null = MessageContent.asRecordPublic(note[TdField.VIDEO]);
    const model: VideoNoteModel = new VideoNoteModel();
    model.durationText = MessageContent.formatDuration(MessageContent.readNumberPublic(note, TdField.DURATION));
    model.length = MessageContent.readNumberPublic(note, TdField.LENGTH);
    model.mini = MessageContent.miniDataOfPublic(note[TdField.MINITHUMBNAIL]);
    if (video === null) {
      return null;
    }
    model.fileId = MessageContent.readNumberPublic(video, TdField.ID);
    if (model.fileId === 0) {
      return null;
    }
    const dims: Record<string, Object> | null = MessageContent.asRecordPublic(video[TdField.DIMENSIONS]);
    if (dims !== null) {
      model.width = MessageContent.readNumberPublic(dims, TdField.WIDTH);
      model.height = MessageContent.readNumberPublic(dims, TdField.HEIGHT);
    }
    // 封面优先 video.thumbnail，退化到 note.thumbnail（1.8.63 两者都是 { file }）
    let thumb: Record<string, Object> | null = MessageContent.asRecordPublic(video[TdField.THUMBNAIL]);
    if (thumb === null) {
      thumb = MessageContent.asRecordPublic(note[TdField.THUMBNAIL]);
    }
    if (thumb !== null) {
      const thumbFile: Record<string, Object> | null = MessageContent.asRecordPublic(thumb[TdField.FILE]);
      if (thumbFile !== null) {
        model.thumbFileId = MessageContent.readNumberPublic(thumbFile, TdField.ID);
      }
    }
    if (model.mini.length === 0) {
      model.mini = MessageContent.miniDataOfPublic(video[TdField.MINITHUMBNAIL]);
    }
    return model;
  }
}
