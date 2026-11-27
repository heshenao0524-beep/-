import 'package:flutter_lina/voice/qwen_realtime_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('default model is flash', () {
    expect(QwenRealtimeClient.defaultModel, 'qwen-audio-3.1-realtime-flash');
  });

  test('applyModel replaces model and keeps other params', () {
    final url = QwenRealtimeClient.applyModel(
      'wss://example.com/api-ws/v1/realtime?model=qwen-audio-3.1-realtime-plus&x=1',
      'qwen-audio-3.1-realtime-flash',
    );
    final uri = Uri.parse(url);
    expect(uri.queryParameters['model'], 'qwen-audio-3.1-realtime-flash');
    expect(uri.queryParameters['x'], '1');
  });

  test('empty model keeps backend url', () {
    const url = 'wss://example.com/r?model=a';
    expect(QwenRealtimeClient.applyModel(url, ''), url);
  });
}
