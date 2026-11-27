import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/utils/media_url.dart';

void main() {
  test('相对视频地址拼上 baseUrl', () {
    const base = 'http://192.168.60.183:8080';
    const path =
        'profile/upload/2026/11/02/031b95fb530eb390c88c7f653e164435_20261102170606A001.mp4';

    expect(resolveMediaUrl(path, baseUrl: base), '$base/$path');
  });

  test('绝对地址、带前导斜杠和空值', () {
    const base = 'http://192.168.60.183:8080/';

    expect(
      resolveMediaUrl('http://cdn.example.com/a.mp4', baseUrl: base),
      'http://cdn.example.com/a.mp4',
    );
    expect(
      resolveMediaUrl('/profile/upload/a.mp4', baseUrl: base),
      'http://192.168.60.183:8080/profile/upload/a.mp4',
    );
    expect(resolveMediaUrl('  ', baseUrl: base), '');
  });
}
