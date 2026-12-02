# 演示页开场语音：如何验收

先确认真机上是正常 App，再从首页和动作详情各进入一次。优先听动作名是否完整，以及下一句能否帮助看示范；换动作不应该重复自我介绍。真人打断时应转为回答，不要补播上一句。离开演示页后不应因上一页的等待或重连再次打招呼。

## 定位声音和日志不一致

`demo_audio_device_smoke.dart` 是单独的 Android 诊断入口，不是产品页面。使用有测试账号的专用真机。在未征得同意的个人设备上不要运行或录音。

1. 先准备可恢复的正常调试 APK；两个构建需使用同一包名/签名，使用 `adb install -r` 保留数据。以 `flutter build apk --debug --no-pub -t tool/diagnostics/demo_audio_device_smoke.dart` 构建诊断版。结束后（包括失败时）恢复正常 App，勿把诊断版分发给用户。
2. 诊断只使用合成的动作资料。不开摄像头、麦克风，不读训练记忆。观察 `[DemoProbe]` 的同一条 `reply`：原始 PCM 的字节数与校验值，应该与 `AudioTrack.write` 实际接受的相同；`playedFrames × 2` 应等于字节数（PCM16 单声道）。`stageAcknowledged` 表示带教回合已收到音频与文字，不表示人耳听清了。
3. 另开没有动作名、用户资料或原字幕的识别会话，只送刚才的音频。`independentSourceASR` 辅助判断模型原声有没有动作名，并非扬声器录音。诊断版把原声 WAV 放在 App 私有缓存 `cache/lina-demo-first.wav` 和 `cache/lina-demo-switch.wav`。需要时用 `adb exec-out run-as com.example.flutter_lina cat cache/lina-demo-first.wav > first.wav` 取出，导出后删除缓存样本。
4. 最终验收要回听**同一句**原声和真机外放（需经同意方可录外放）。判断分三层：原声是否清楚；本机是否完整送播；真实距离、音量和输出设备下是否听清。不要用字幕、首个音频包、播放头或另一次生成代替回听。

## 不用真机跑的校验

在仓库根目录将 `PcmBlockWriter.java` 与 `tool/diagnostics/android/PcmBlockWriterTest.java` 用 `javac -d <临时目录>` 编译，运行 `java -cp <临时目录> com.lib.flutter_pcm_sound.PcmBlockWriterTest`。覆盖非零偏移、部分写入、中途零写入、持续零写入与错误返回。Dart 回归另外验证只确认本轮开场、过期页面不回放、准备确认和纠错的阶段边界。

### 2026-12-01 三星 SM-S9360 记录（合成资料、真实千问连接）

纯 `system` 条目的新会话被服务端拒绝生成。保留 API 要求的 `user` 传输角色，显式区分页面来源和用户真实发言。另一次测试收到 1.36 秒非零 PCM，模型转写和独立辨听均为空，但播放字节校验和帧数完整。它不是纯静音，也不能当作完成了一句带教，更不是对用户原来那次故障的录音。

最终复测，首场/换动作各一条。原声分别为 341,760 / 291,840 字节，播放头分别走到 170,880 / 145,920 帧，两条写入校验均与各自的原声相符。只听波形的独立识别均辨出“蝴蝶机夹胸”和后面的示范提示。验证止于系统播放头，没有采集扬声器声场或用户声音。
