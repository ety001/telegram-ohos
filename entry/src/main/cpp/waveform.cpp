// 语音波形提取（F29）—— 原创实现。
//
// 职责：把本地音频文件（aac/m4a、ogg/opus 等 AVCodec 支持格式）解码成 PCM，
// 按时间轴均分为 N 段取每段幅度峰值，量化成 TDLib 需要的 5 bit 样本，
// 再按「5 bit 大端打包 + base64」输出，供 inputMessageVoiceNote.waveform 使用。
//
// 为什么放 native：HarmonyOS 的 ArkTS 媒体 API 不提供解封装/解码入口（只有播放器与录制器），
// 要用 AVDemuxer + AudioCodec 只能走 C API，故与既有 tdnapi 桥同模块承载。
//
// 线程模型：JS 线程只做参数收集 → napi_create_async_work 交给普通线程池执行
// → 完成回调里 resolve（成功）/ reject（失败）。解码器自身回调在 codec 线程，
// 与执行线程之间用 mutex + condition_variable 同步。
#include <napi/native_api.h>

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avsource.h>

#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

#include <cstring>

#include <zlib.h>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {

constexpr int kDefaultBuckets = 100;
constexpr int32_t kMaxSampleRate = 192000;
constexpr int kMaxDecodeSeconds = 120;  // 解码上限（语音消息最长 1 分钟量级，留两倍余量）

std::string Base64Encode(const std::vector<uint8_t> &bytes) {
  static const char *kTable = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve((bytes.size() + 2) / 3 * 4);
  size_t i = 0;
  while (i + 2 < bytes.size()) {
    const uint32_t chunk = (static_cast<uint32_t>(bytes[i]) << 16) |
                           (static_cast<uint32_t>(bytes[i + 1]) << 8) | bytes[i + 2];
    out.push_back(kTable[(chunk >> 18) & 0x3F]);
    out.push_back(kTable[(chunk >> 12) & 0x3F]);
    out.push_back(kTable[(chunk >> 6) & 0x3F]);
    out.push_back(kTable[chunk & 0x3F]);
    i += 3;
  }
  if (i + 1 == bytes.size()) {
    const uint32_t chunk = static_cast<uint32_t>(bytes[i]) << 16;
    out.push_back(kTable[(chunk >> 18) & 0x3F]);
    out.push_back(kTable[(chunk >> 12) & 0x3F]);
    out.push_back('=');
    out.push_back('=');
  } else if (i + 2 == bytes.size()) {
    const uint32_t chunk = (static_cast<uint32_t>(bytes[i]) << 16) |
                           (static_cast<uint32_t>(bytes[i + 1]) << 8);
    out.push_back(kTable[(chunk >> 18) & 0x3F]);
    out.push_back(kTable[(chunk >> 12) & 0x3F]);
    out.push_back(kTable[(chunk >> 6) & 0x3F]);
    out.push_back('=');
  }
  return out;
}

/** 5 bit 大端打包：100 段 = 500 bit = 62.5 字节 → 63 字节（末字节补 0） */
std::string PackFiveBit(const std::vector<int> &values) {
  uint32_t acc = 0;
  int bits = 0;
  std::vector<uint8_t> bytes;
  bytes.reserve(values.size() * 5 / 8 + 1);
  for (const int value : values) {
    acc = (acc << 5) | (static_cast<uint32_t>(value) & 0x1F);
    bits += 5;
    while (bits >= 8) {
      bits -= 8;
      bytes.push_back(static_cast<uint8_t>((acc >> bits) & 0xFF));
    }
  }
  if (bits > 0) {
    bytes.push_back(static_cast<uint8_t>((acc << (8 - bits)) & 0xFF));
  }
  return Base64Encode(bytes);
}

struct DecodeContext {
  OH_AVDemuxer *demuxer = nullptr;
  uint32_t track = 0;
  OH_AVCodec *codec = nullptr;
  std::mutex mutex;
  std::condition_variable cv;
  bool inputDone = false;
  bool outputDone = false;
  bool failed = false;
  int32_t sampleRate = 0;
  int64_t maxSamples = 0;
  std::vector<int16_t> pcm;  // 交错 PCM（s16le）
};

/** 输入回调：从解封装器读一帧塞进 codec 输入缓冲；读完置 EOS */
void OnNeedInputBuffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData) {
  DecodeContext *ctx = static_cast<DecodeContext *>(userData);
  if (ctx == nullptr) {
    return;
  }
  OH_AVErrCode ret = OH_AVDemuxer_ReadSampleBuffer(ctx->demuxer, ctx->track, buffer);
  OH_AVCodecBufferAttr attr;
  std::memset(&attr, 0, sizeof(attr));
  if (ret != AV_ERR_OK) {
    attr.size = 0;
    attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
    OH_AVBuffer_SetBufferAttr(buffer, &attr);
    OH_AudioCodec_PushInputBuffer(codec, index);
    return;
  }
  if (OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK) {
    attr.size = 0;
    attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
    OH_AVBuffer_SetBufferAttr(buffer, &attr);
    OH_AudioCodec_PushInputBuffer(codec, index);
    return;
  }
  OH_AudioCodec_PushInputBuffer(codec, index);
}

/** 输出回调：取 PCM 追加（到上限为止），EOS 时置完成位 */
void OnNewOutputBuffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData) {
  DecodeContext *ctx = static_cast<DecodeContext *>(userData);
  if (ctx == nullptr || buffer == nullptr) {
    return;
  }
  OH_AVCodecBufferAttr attr;
  std::memset(&attr, 0, sizeof(attr));
  if (OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK && attr.size > 0) {
    const uint8_t *addr = OH_AVBuffer_GetAddr(buffer);
    if (addr != nullptr) {
      std::lock_guard<std::mutex> lock(ctx->mutex);
      const int64_t room = ctx->maxSamples - static_cast<int64_t>(ctx->pcm.size());
      if (room > 0) {
        const int64_t count = std::min<int64_t>(room, attr.size / 2);
        const int16_t *samples = reinterpret_cast<const int16_t *>(addr);
        ctx->pcm.insert(ctx->pcm.end(), samples, samples + count);
      }
    }
  }
  const bool eos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
  OH_AudioCodec_FreeOutputBuffer(codec, index);
  if (eos) {
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->outputDone = true;
    ctx->cv.notify_all();
  }
}

void OnCodecError(OH_AVCodec * /*codec*/, int32_t /*errorCode*/, void *userData) {
  DecodeContext *ctx = static_cast<DecodeContext *>(userData);
  if (ctx == nullptr) {
    return;
  }
  std::lock_guard<std::mutex> lock(ctx->mutex);
  ctx->failed = true;
  ctx->outputDone = true;
  ctx->cv.notify_all();
}

void OnStreamChanged(OH_AVCodec * /*codec*/, OH_AVFormat * /*format*/, void * /*userData*/) {}

/**
 * 解封装 + 解码 → PCM（s16le 交错）。
 * 调用方负责 close(fd)。成功返回 true 且 pcm 非空。
 */
bool DecodeToPcm(int32_t fd, int64_t fileSize, DecodeContext *ctx) {
  OH_AVSource *source = OH_AVSource_CreateWithFD(fd, 0, fileSize);
  if (source == nullptr) {
    return false;
  }
  OH_AVFormat *sourceFormat = OH_AVSource_GetSourceFormat(source);
  int32_t trackCount = 0;
  if (sourceFormat == nullptr ||
      !OH_AVFormat_GetIntValue(sourceFormat, OH_MD_KEY_TRACK_COUNT, &trackCount) ||
      trackCount <= 0) {
    if (sourceFormat != nullptr) {
      OH_AVFormat_Destroy(sourceFormat);
    }
    OH_AVSource_Destroy(source);
    return false;
  }
  OH_AVFormat_Destroy(sourceFormat);

  OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(source);
  if (demuxer == nullptr) {
    OH_AVSource_Destroy(source);
    return false;
  }

  // 选第一条音频轨
  uint32_t audioTrack = 0;
  OH_AVFormat *trackFormat = nullptr;
  bool found = false;
  for (int32_t i = 0; i < trackCount; ++i) {
    OH_AVFormat *format = OH_AVSource_GetTrackFormat(source, i);
    if (format == nullptr) {
      continue;
    }
    const char *mime = nullptr;
    OH_AVFormat_GetStringValue(format, OH_MD_KEY_CODEC_MIME, &mime);
    const bool isAudio = mime != nullptr && std::string(mime).rfind("audio/", 0) == 0;
    if (isAudio && !found) {
      audioTrack = static_cast<uint32_t>(i);
      trackFormat = format;
      found = true;
      continue;
    }
    OH_AVFormat_Destroy(format);
  }
  if (!found || trackFormat == nullptr) {
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVSource_Destroy(source);
    return false;
  }

  const char *mime = nullptr;
  OH_AVFormat_GetStringValue(trackFormat, OH_MD_KEY_CODEC_MIME, &mime);
  if (mime == nullptr) {
    OH_AVFormat_Destroy(trackFormat);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVSource_Destroy(source);
    return false;
  }
  int32_t sampleRate = 0;
  int32_t channels = 0;
  OH_AVFormat_GetIntValue(trackFormat, OH_MD_KEY_AUD_SAMPLE_RATE, &sampleRate);
  OH_AVFormat_GetIntValue(trackFormat, OH_MD_KEY_AUD_CHANNEL_COUNT, &channels);
  if (sampleRate <= 0 || sampleRate > kMaxSampleRate) {
    sampleRate = 48000;
  }
  if (channels <= 0) {
    channels = 1;
  }

  if (OH_AVDemuxer_SelectTrackByID(demuxer, audioTrack) != AV_ERR_OK) {
    OH_AVFormat_Destroy(trackFormat);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVSource_Destroy(source);
    return false;
  }

  OH_AVCodec *codec = OH_AudioCodec_CreateByMime(mime, false);
  if (codec == nullptr) {
    OH_AVFormat_Destroy(trackFormat);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVSource_Destroy(source);
    return false;
  }

  ctx->demuxer = demuxer;
  ctx->track = audioTrack;
  ctx->codec = codec;
  ctx->sampleRate = sampleRate;
  ctx->maxSamples = static_cast<int64_t>(kMaxDecodeSeconds) * sampleRate * channels;

  OH_AVCodecCallback callback;
  callback.onError = OnCodecError;
  callback.onStreamChanged = OnStreamChanged;
  callback.onNeedInputBuffer = OnNeedInputBuffer;
  callback.onNewOutputBuffer = OnNewOutputBuffer;
  bool ok = OH_AudioCodec_RegisterCallback(codec, callback, ctx) == AV_ERR_OK &&
            OH_AudioCodec_Configure(codec, trackFormat) == AV_ERR_OK &&
            OH_AudioCodec_Prepare(codec) == AV_ERR_OK &&
            OH_AudioCodec_Start(codec) == AV_ERR_OK;
  OH_AVFormat_Destroy(trackFormat);

  if (ok) {
    std::unique_lock<std::mutex> lock(ctx->mutex);
    // 解码器靠输入回调驱动；这里只等输出 EOS（或错误）完成。
    ctx->cv.wait_for(lock, std::chrono::seconds(30),
                     [ctx]() { return ctx->failed || ctx->outputDone; });
    ok = !ctx->failed;
  }

  OH_AudioCodec_Stop(codec);
  OH_AudioCodec_Destroy(codec);
  ctx->codec = nullptr;
  OH_AVDemuxer_Destroy(demuxer);
  OH_AVSource_Destroy(source);
  ctx->demuxer = nullptr;
  return ok;
}

/** 主入口（在工作线程执行）：文件 → base64(5bit 波形) */
bool ExtractWaveform(const std::string &path, int buckets, std::string *out) {
  if (buckets <= 0 || buckets > 1000) {
    buckets = kDefaultBuckets;
  }
  const int32_t fd = open(path.c_str(), O_RDONLY);
  if (fd < 0) {
    return false;
  }
  struct stat st;
  if (fstat(fd, &st) != 0 || st.st_size <= 0) {
    close(fd);
    return false;
  }

  DecodeContext ctx;
  const bool decoded = DecodeToPcm(fd, static_cast<int64_t>(st.st_size), &ctx);
  close(fd);
  if (!decoded || ctx.pcm.empty()) {
    return false;
  }

  // 分段取峰值（多声道按全部样本混算，取绝对值最大）
  std::vector<int> peaks(static_cast<size_t>(buckets), 0);
  const int64_t total = static_cast<int64_t>(ctx.pcm.size());
  const int64_t perBucket = std::max<int64_t>(1, total / buckets);
  int maxPeak = 0;
  for (int b = 0; b < buckets; ++b) {
    const int64_t begin = b * perBucket;
    if (begin >= total) {
      break;
    }
    const int64_t end = (b == buckets - 1) ? total : std::min<int64_t>(total, begin + perBucket);
    int peak = 0;
    for (int64_t i = begin; i < end; ++i) {
      const int value = std::abs(static_cast<int>(ctx.pcm[static_cast<size_t>(i)]));
      if (value > peak) {
        peak = value;
      }
    }
    peaks[static_cast<size_t>(b)] = peak;
    if (peak > maxPeak) {
      maxPeak = peak;
    }
  }
  if (maxPeak <= 0) {
    return false;
  }

  // 归一化到 0..31：先用 sqrt 压缩动态范围（贴近官方观感），再按最大值拉满
  std::vector<double> shaped(peaks.size(), 0.0);
  double maxShaped = 0.0;
  for (size_t i = 0; i < peaks.size(); ++i) {
    shaped[i] = std::sqrt(static_cast<double>(peaks[i]));
    maxShaped = std::max(maxShaped, shaped[i]);
  }
  std::vector<int> quantized(peaks.size(), 0);
  for (size_t i = 0; i < peaks.size(); ++i) {
    const double ratio = maxShaped > 0.0 ? shaped[i] / maxShaped : 0.0;
    int value = static_cast<int>(std::lround(ratio * 31.0));
    // 有声音的段至少 1 格，避免整段被判成静音
    if (peaks[i] > 0 && value == 0) {
      value = 1;
    }
    quantized[i] = std::min(31, std::max(0, value));
  }

  *out = PackFiveBit(quantized);
  return !out->empty();
}

// ----------------------------- NAPI 封装 -----------------------------
struct WaveformTask {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  std::string path;
  int buckets = kDefaultBuckets;
  std::string result;
  bool ok = false;
};

void ExecuteExtract(napi_env /*env*/, void *data) {
  WaveformTask *task = static_cast<WaveformTask *>(data);
  task->ok = ExtractWaveform(task->path, task->buckets, &task->result);
}

void CompleteExtract(napi_env env, napi_status status, void *data) {
  WaveformTask *task = static_cast<WaveformTask *>(data);
  napi_value result = nullptr;
  if (status == napi_ok && task->ok) {
    napi_create_string_utf8(env, task->result.c_str(), task->result.size(), &result);
    napi_resolve_deferred(env, task->deferred, result);
  } else {
    napi_value message = nullptr;
    napi_create_string_utf8(env, "extractWaveform failed", NAPI_AUTO_LENGTH, &message);
    napi_value error = nullptr;
    napi_create_error(env, nullptr, message, &error);
    napi_reject_deferred(env, task->deferred, error);
  }
  napi_delete_async_work(env, task->work);
  delete task;
}

napi_value ExtractWaveformAsync(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2] = {nullptr, nullptr};
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1) {
    napi_throw_type_error(env, nullptr, "extractWaveform(path, buckets)");
    return nullptr;
  }
  size_t length = 0;
  if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &length) != napi_ok) {
    napi_throw_type_error(env, nullptr, "extractWaveform: path must be a string");
    return nullptr;
  }
  auto *task = new WaveformTask();
  task->path.resize(length + 1);
  size_t copied = 0;
  napi_get_value_string_utf8(env, argv[0], &task->path[0], length + 1, &copied);
  task->path.resize(copied);
  if (argc >= 2) {
    int32_t buckets = kDefaultBuckets;
    if (napi_get_value_int32(env, argv[1], &buckets) == napi_ok && buckets > 0) {
      task->buckets = buckets;
    }
  }

  napi_value promise = nullptr;
  if (napi_create_promise(env, &task->deferred, &promise) != napi_ok) {
    delete task;
    return nullptr;
  }
  napi_value resourceName = nullptr;
  napi_create_string_utf8(env, "extractWaveform", NAPI_AUTO_LENGTH, &resourceName);
  if (napi_create_async_work(env, nullptr, resourceName, ExecuteExtract, CompleteExtract, task,
                             &task->work) != napi_ok) {
    napi_value message = nullptr;
    napi_create_string_utf8(env, "napi_create_async_work failed", NAPI_AUTO_LENGTH, &message);
    napi_value error = nullptr;
    napi_create_error(env, nullptr, message, &error);
    napi_reject_deferred(env, task->deferred, error);
    delete task;
    return promise;
  }
  napi_queue_async_work(env, task->work);
  return promise;
}

}  // namespace

extern "C" napi_value tdnapi_extractWaveform(napi_env env, napi_callback_info info) {
  return ExtractWaveformAsync(env, info);
}

// F11：gzip 解压（.tgs = gzip(lottie json)）。ArkTS 的 zlib.decompressFile 只吃 zip，
// 单文件 gzip 只能自己 inflate。同步实现（贴纸 JSON 几十 KB，毫秒级）。
static bool InflateGzipFile(const std::string &path, std::string *outJson) {
  const int32_t fd = open(path.c_str(), O_RDONLY);
  if (fd < 0) {
    return false;
  }
  struct stat st;
  if (fstat(fd, &st) != 0 || st.st_size <= 0) {
    close(fd);
    return false;
  }
  std::vector<uint8_t> compressed(static_cast<size_t>(st.st_size));
  ssize_t readBytes = 0;
  size_t offset = 0;
  while (offset < compressed.size()) {
    readBytes = read(fd, compressed.data() + offset, compressed.size() - offset);
    if (readBytes <= 0) {
      break;
    }
    offset += static_cast<size_t>(readBytes);
  }
  close(fd);
  if (offset != compressed.size()) {
    return false;
  }
  if (compressed.size() < 2 || compressed[0] != 0x1F || compressed[1] != 0x8B) {
    return false;  // 非 gzip 魔数
  }

  z_stream stream;
  std::memset(&stream, 0, sizeof(stream));
  // 15 + 16：gzip 封装
  if (inflateInit2(&stream, 15 + 16) != Z_OK) {
    return false;
  }
  stream.next_in = compressed.data();
  stream.avail_in = static_cast<uInt>(compressed.size());
  std::string json;
  constexpr size_t kChunk = 32 * 1024;
  int status = Z_OK;
  do {
    const size_t base = json.size();
    json.resize(base + kChunk);
    stream.next_out = reinterpret_cast<Bytef *>(&json[base]);
    stream.avail_out = static_cast<uInt>(kChunk);
    status = inflate(&stream, Z_NO_FLUSH);
    json.resize(base + (kChunk - stream.avail_out));
    if (status != Z_OK && status != Z_STREAM_END) {
      inflateEnd(&stream);
      return false;
    }
  } while (status != Z_STREAM_END);
  inflateEnd(&stream);
  *outJson = std::move(json);
  return !outJson->empty();
}

extern "C" napi_value tdnapi_inflateGzip(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1) {
    napi_throw_type_error(env, nullptr, "inflateGzip(path)");
    return nullptr;
  }
  size_t length = 0;
  if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &length) != napi_ok) {
    napi_throw_type_error(env, nullptr, "inflateGzip: path must be a string");
    return nullptr;
  }
  std::string path(length + 1, '\0');
  size_t copied = 0;
  napi_get_value_string_utf8(env, argv[0], &path[0], length + 1, &copied);
  path.resize(copied);

  std::string json;
  if (!InflateGzipFile(path, &json)) {
    napi_value message = nullptr;
    napi_create_string_utf8(env, "inflateGzip failed", NAPI_AUTO_LENGTH, &message);
    napi_value error = nullptr;
    napi_create_error(env, nullptr, message, &error);
    napi_throw(env, error);
    return nullptr;
  }
  napi_value result = nullptr;
  napi_create_string_utf8(env, json.c_str(), json.size(), &result);
  return result;
}
