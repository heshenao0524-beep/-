import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';

void main() {
  test('录音进通话模式并外放：Lina 的声音走扬声器而不是听筒', () {
    final android = RecordMicInput.config.androidConfig;

    expect(android.audioManagerMode, AudioManagerMode.modeInCommunication);
    expect(android.speakerphone, isTrue);
  });

  test('音源用语音通话模式，开系统回声消除和降噪', () {
    final cfg = RecordMicInput.config;
    final android = cfg.androidConfig;

    expect(android.audioSource, AndroidAudioSource.voiceCommunication);
    expect(cfg.echoCancel, isTrue);
    expect(cfg.noiseSuppress, isTrue);
    expect(cfg.iosConfig.categoryOptions, contains(IosAudioCategoryOption.defaultToSpeaker));
  });
}
