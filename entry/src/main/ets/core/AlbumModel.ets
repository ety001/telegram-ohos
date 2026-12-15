/**
 * 相册（media album）聚合模型（F08）。
 *
 * TDLib 1.8.63：同一 `media_album_id` 的连续消息在客户端合并显示为一条「相册气泡」
 * （官方 `history_view_media_grouped.cpp` + `ui/grouped_layout.cpp`）。
 *
 * 渲染策略（本项目裁剪版，见 `docs/todo/F08-media-album.md` §4）：
 * - 2 图：左右等高两格
 * - 3 图：左大（2/3 宽）+ 右上下两小
 * - 4 图：2×2
 * - 5+ ：3 列等宽网格（最多 10 张，官方同上限）
 */
import { MessageBubbleModel } from '../components/MessageBubble';
import { MediaKind } from './MessageContent';

/** 相册内单张图/视频的展示信息（从各成员气泡模型拍平，避免重复解析 content） */
export class AlbumItem {
  messageId: number = 0;
  /** 'photo' | 'video' */
  kind: string = 'photo';
  /** 图片：选中档 file id；视频：封面 file id（视频本体见 videoFileId） */
  fileId: number = 0;
  /** 图片 minithumbnail data URI（视频为封面 minithumbnail） */
  mini: string = '';
  /** 视频本体 file id（kind=video） */
  videoFileId: number = 0;
  /** 视频本地路径（点击播放用，取宿主 store） */
  videoThumbFileId: number = 0;
  width: number = 0;
  height: number = 0;
  durationText: string = '';

  static of(bubble: MessageBubbleModel): AlbumItem {
    const item: AlbumItem = new AlbumItem();
    item.messageId = bubble.messageId;
    if (bubble.mediaKind === MediaKind.VIDEO) {
      item.kind = 'video';
      item.fileId = bubble.videoThumbFileId;
      item.videoThumbFileId = bubble.videoThumbFileId;
      item.videoFileId = bubble.videoFileId;
      item.mini = bubble.videoMini;
      item.width = bubble.videoWidth;
      item.height = bubble.videoHeight;
      item.durationText = bubble.videoDurationText;
    } else {
      item.kind = 'photo';
      item.fileId = bubble.photoFileId;
      item.mini = bubble.photoMini;
      item.width = bubble.photoWidth;
      item.height = bubble.photoHeight;
    }
    return item;
  }

  /** 是否有可显示的图（photo:选中档 / video:封面） */
  downloadable(): boolean {
    return this.fileId !== 0;
  }
}

/** 相册布局格（0~1 的归一化坐标，渲染时乘以容器宽高） */
export class AlbumCell {
  x: number = 0;
  y: number = 0;
  w: number = 1;
  h: number = 1;
  index: number = 0;

  constructor(index: number, x: number, y: number, w: number, h: number) {
    this.index = index;
    this.x = x;
    this.y = y;
    this.w = w;
    this.h = h;
  }

  /** 该格是否显示为方形（决定视频播放角标比例） */
  square(): boolean {
    return Math.abs(this.w - this.h) < 0.01;
  }
}

/** 按数量生成布局（与官方 grouped_layout 的常见分支对应） */
export function albumCells(count: number): Array<AlbumCell> {
  const cells: Array<AlbumCell> = [];
  if (count <= 1) {
    cells.push(new AlbumCell(0, 0, 0, 1, 1));
    return cells;
  }
  if (count === 2) {
    cells.push(new AlbumCell(0, 0, 0, 0.5, 1));
    cells.push(new AlbumCell(1, 0.5, 0, 0.5, 1));
    return cells;
  }
  if (count === 3) {
    // 左大（2/3 宽）+ 右上下两格
    cells.push(new AlbumCell(0, 0, 0, 0.665, 1));
    cells.push(new AlbumCell(1, 0.665, 0, 0.335, 0.5));
    cells.push(new AlbumCell(2, 0.665, 0.5, 0.335, 0.5));
    return cells;
  }
  if (count === 4) {
    for (let i = 0; i < 4; i++) {
      cells.push(new AlbumCell(i, (i % 2) * 0.5, Math.floor(i / 2) * 0.5, 0.5, 0.5));
    }
    return cells;
  }
  // 5+：3 列网格（行数按需；官方最多 10 张）
  const visible: number = Math.min(count, 9);
  const rows: number = Math.ceil(visible / 3);
  const cellH: number = 1 / rows;
  for (let i = 0; i < visible; i++) {
    const col: number = i % 3;
    const row: number = Math.floor(i / 3);
    cells.push(new AlbumCell(i, col / 3, row * cellH, 1 / 3, cellH));
  }
  return cells;
}
