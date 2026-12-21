/**
 * libtdnapi.so —— ArkTS ↔ TDLib NAPI 桥的类型声明（纯 JSON 字符串透传，无协议解析）。
 * 实现见 entry/src/main/cpp/tdnapi_bridge.cpp。
 */

/** 打开 TDLib 日志回调（verbosity 0=FATAL..5=DEBUG；经 hilog tag TdlibNative 输出，诊断用） */
export const initLog: (verbosity: number) => void;

/** 创建 TDLib client，返回 client_id（td_create_client_id） */
export const createClient: () => number;

/** 异步发送请求（td_send）；回复经 startReceiving 的回调送达 */
export const send: (clientId: number, request: string) => void;

/** 同步执行请求（td_execute）；登录前的配置类请求（如 getOption(version)）用 */
export const executeSync: (clientId: number, request: string) => string;

/**
 * 启动后台接收线程：td_receive 循环 + threadsafe function 回推。
 * 返回 false = 参数非法或已在接收（幂等）；true = 已启动
 */
export const startReceiving: (clientId: number, callback: (update: string) => void) => boolean;

/** 停止接收线程（join + TSF 释放）；未启动时也返回 true（幂等） */
export const stopReceiving: () => boolean;

/**
 * 语音波形提取（F29）：本地音频文件 → 解封装 + 解码 → 按时间轴分 buckets 段取峰值
 * → 5 bit 量化 → 大端打包 → base64（100 段 = 63 字节，即 TDLib inputMessageVoiceNote.waveform 格式）。
 * 失败（文件非法/解码失败/全静音）reject。实现见 waveform.cpp。
 */
export const extractWaveform: (path: string, buckets?: number) => Promise<string>;

/**
 * gzip 解压（F11）：.tgs = gzip(lottie json)。ArkTS 的 zlib.decompressFile 只支持 zip，
 * 单文件 gzip 走这里。返回解压后的 UTF-8 文本；失败 throw。
 */
export const inflateGzip: (path: string) => string;
