/**
 * 存储占用统计与清理（F21）。
 *
 * 目录布局（见 AuthService 的 setTdlibParameters）：
 * - `filesDir/tdlib/db`    TDLib 消息数据库（.binlog 等，删了要重新同步）
 * - `filesDir/tdlib/files` TDLib 媒体文件（可重新下载）
 * - `cacheDir`             应用自有临时缓存（地图瓦片、播放临时文件等）
 *
 * 统计走同步 listFileSync/statSync 递归：目录规模在几千文件量级，页面打开时算一次足够。
 * 清理只删「可重新获取」的目录（媒体 + 应用缓存），**不动数据库**。
 */
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'FileStats';
const LOG_DOMAIN: number = 0x0012;

export class DirUsage {
  bytes: number = 0;
  files: number = 0;
}

export class StorageUsage {
  db: DirUsage = new DirUsage();
  media: DirUsage = new DirUsage();
  cache: DirUsage = new DirUsage();
}

export class FileStats {
  /** 递归统计目录占用（不存在/无权限 → 全 0，不抛） */
  static measure(dir: string): DirUsage {
    const out: DirUsage = new DirUsage();
    FileStats.walk(dir, out, 0);
    return out;
  }

  private static walk(dir: string, out: DirUsage, depth: number): void {
    if (depth > 12) {
      return; // 防御：异常深的目录树不追（避免符号链接环）
    }
    let names: Array<string> = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (err) {
      return;
    }
    for (let i = 0; i < names.length; i++) {
      const full: string = `${dir}/${names[i]}`;
      try {
        const stat: fileIo.Stat = fileIo.statSync(full);
        if (stat.isDirectory()) {
          FileStats.walk(full, out, depth + 1);
        } else {
          out.files += 1;
          out.bytes += stat.size;
        }
      } catch (err) {
        // 单个条目失败跳过
      }
    }
  }

  /** 清空目录内容（保留目录本身）；返回删除的文件数 */
  static clear(dir: string): number {
    let removed: number = 0;
    let names: Array<string> = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (err) {
      return 0;
    }
    for (let i = 0; i < names.length; i++) {
      const full: string = `${dir}/${names[i]}`;
      try {
        if (fileIo.statSync(full).isDirectory()) {
          removed += FileStats.clear(full);
          try {
            fileIo.rmdirSync(full);
          } catch (err) {
          }
        } else {
          fileIo.unlinkSync(full);
          removed += 1;
        }
      } catch (err) {
        // 正在被使用的文件删不掉：忽略，下次再清
      }
    }
    hilog.info(LOG_DOMAIN, TAG, 'clear %{public}s removed=%{public}d', dir, removed);
    return removed;
  }

  /** 字节 → 人类可读（B/KB/MB/GB，保留一位小数） */
  static format(bytes: number): string {
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    const kb: number = bytes / 1024;
    if (kb < 1024) {
      return `${kb.toFixed(1)} KB`;
    }
    const mb: number = kb / 1024;
    if (mb < 1024) {
      return `${mb.toFixed(1)} MB`;
    }
    return `${(mb / 1024).toFixed(2)} GB`;
  }
}
