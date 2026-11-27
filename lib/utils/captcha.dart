import 'dart:convert';
import 'dart:typed_data';

Uint8List decodeCaptchaImage(String image) {
  final base64Image = image.contains(',') ? image.split(',').last : image;
  return base64Decode(base64Image);
}
