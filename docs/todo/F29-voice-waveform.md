# F29 语音发送波形

## 1 事实

- TDLib `inputMessageVoiceNote.waveform` 是**客户端算的**：Telegram 服务端只存客户端给的值，
  不给补算。官方口径 = **100 段 × 5 bit（0..31）**，按 5 bit 大端紧密打包 → 500 bit = 62.5 字节
  （实现补零成 63 字节）→ base64（84 字符）。
- 缺省即无波形：接收方看到一条平直波形条——所以「自己的语音有波形、别人的没有」是典型症状。
- HarmonyOS **ArkTS 侧没有解封装/解码 API**：`@ohos.multimedia.media` 只有 AVPlayer/AVRecorder/
  AVTranscoder/Metadata 等，`AVDemuxer`、`AudioCodec` 只有 C API（`multimedia/player_framework`）。
  故波形提取必须放 native，挂到既有 `libtdnapi.so`。

## 2 实现

- **native `entry/src/main/cpp/waveform.cpp`**（原创）：
  1. `OH_AVSource_CreateWithFD` → 遍历 track 取第一条 `audio/*`；
  2. `OH_AVDemuxer_CreateWithSource` + `SelectTrackByID`；
  3. `OH_AudioCodec_CreateByMime(mime, false)` + `RegisterCallback`（OnNeedInputBuffer 里
     `OH_AVDemuxer_ReadSampleBuffer` 直接填 codec 输入缓冲；OnNewOutputBuffer 收 PCM，EOS 置完成位）；
  4. PCM(s16le 交错) 按 `total/buckets` 分段取 `max|sample|`；
  5. 幅度先 `sqrt` 压缩再用全局峰值归一化到 0..31（有声音的段至少 1 格）；
  6. 5 bit 大端打包 + 自实现 base64。
  线程模型：JS 侧 `napi_create_async_work` 丢线程池，完成回调 resolve/reject（不阻塞 UI）。
- CMake：`tdnapi` 加编 `waveform.cpp`，链接 `libnative_media_{core,avsource,avdemuxer,codecbase,acodec}.so`。
- **ArkTS `core/VoiceWaveform.ets`**：`VoiceWaveform.extract(path)` → base64 或 `''`（失败不抛）。
- `MessageStore.sendVoiceNote(chatId, path, dur, waveform='')`：`inputMessageVoiceNote.waveform`
  与本地占位 `voiceNote.waveform` 同传（占位立刻有真实波形，不必等服务端回包）。
- `ChatPanel.stopRecordingAndSend`：录完先算波形再发，提取失败降级空串（不阻塞发送）。
- 语音气泡侧本来就会解 base64 画 100 根柱（`MessageBubble.decodeWaveform` → 3..17vp）。

## 3 验收

| # | 验收项 | 结果 |
|---|---|---|
| 1 | native 编译 + 四门禁（架构/链接/符号/脱敏） | ✅ `scripts/build-napi-bridge.sh` 全绿（符号门禁已加 `tdnapi_extractWaveform`） |
| 2 | 解封装+解码+PCM+分段+量化+打包 端到端正确 | ✅ 用 ffmpeg 造 4 段（0.05/0.3/0.65/1.0 幅度、各 1s、AAC/m4a）→ 输出 84 字符 base64，解码后 **25 段 7 / 25 段 17 / 25 段 25 / 25 段 31**，与 `sqrt(amp)*31` 期望值逐段吻合 |
| 3 | 失败降级 | ✅ 空路径/非法文件 reject → `VoiceWaveform` 返回空串 |
| 4 | 真实录音 → 发送带波形 | ⚠️ 本环境服务端请求全超时，且注入占位未走通语音内容解析（渲染成 `[语音]` 占位）→ 未端到端验证 |
| 5 | ogg/opus（对端格式） | ⚠️ 未验：rawfile 换 `.ogg` 后资源读取失败，未继续深挖（我方录音固定 AAC/m4a，中转不依赖该分支） |

## 4 遗留

- **真实录音链路未端到端验证**（麦克风 + 发送都被环境挡住）。恢复环境后第一步：录 2s →
  看 `sendVoiceNote: ... wf=84` → 气泡立刻出波形 → 发送成功后再看对端。
- 波形归一化是「按本段最大值拉满」，官方用全局固定映射（说话轻的语音会显得偏满）；
  拿到真实录音样本后再校准。
- `waveform.cpp` 未做流式（整段解码进内存，上限 120s），语音消息够用；若将来做长音频文件预览需改流式。
- 注入验证受 `MessageStore` 占位内容解析限制（无 `voice` 文件时渲染成 `[语音]`），
  与 F29 本身无关，记录备查。
