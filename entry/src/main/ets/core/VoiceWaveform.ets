/**
 * 语音波形（F29）：把本地录音解码成 PCM 后按官方算法压成 100×5bit 的 base64，
 * 供 inputMessageVoiceNote.waveform 使用（TDLib 不生成波形，服务端只存客户端给的）。
 *
 * 算法常量对齐官方观感：100 段、5 bit（0-31）、大端打包 → 63 字节 base64。
 * 失败一律回空串，由调用方降级为"不带波形发送"（不阻塞发送链路）。
 */
import { extractWaveform } from 'libtdnapi.so';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'VoiceWaveform';
const LOG_DOMAIN: number = 0x0012;

/** 官方语音消息波形段数（tdesktop/TDLib 文档一致） */
export const WAVEFORM_BUCKETS: number = 100;

export class VoiceWaveform {
  /**
   * 提取波形。path = 沙盒内音频文件绝对路径。
   * 返回 base64 波形串；任何失败返回 ''（仅记错误，不抛）。
   */
  static async extract(path: string): Promise<string> {
    if (path.length === 0) {
      return '';
    }
    try {
      const waveform: string = await extractWaveform(path, WAVEFORM_BUCKETS);
      hilog.info(LOG_DOMAIN, TAG, 'extract ok: len=%{public}d', waveform.length);
      return waveform;
    } catch (err) {
      hilog.warn(LOG_DOMAIN, TAG, 'extract failed: %{public}s', `${err}`);
      return '';
    }
  }
}
