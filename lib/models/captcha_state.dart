import 'dart:typed_data';

class CaptchaState {
  const CaptchaState({
    this.enabled = true,
    this.uuid = '',
    this.imageBytes,
    this.isLoading = false,
    this.error,
  });

  factory CaptchaState.empty({String? error}) => CaptchaState(error: error);

  final bool enabled;
  final String uuid;
  final Uint8List? imageBytes;
  final bool isLoading;
  final String? error;

  CaptchaState copyWith({bool? isLoading, String? error}) {
    return CaptchaState(
      enabled: enabled,
      uuid: uuid,
      imageBytes: imageBytes,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}
