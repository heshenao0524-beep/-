import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

/// 头像来源：相机 / 图库。
enum AvatarSource { camera, gallery }

/// 选头像过程中的可展示错误（权限不足等）。
class AvatarPickException implements Exception {
  const AvatarPickException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 从底部弹出「选择头像」面板，返回用户选择的来源；取消返回 null。
Future<AvatarSource?> showAvatarSourceSheet(BuildContext context) {
  return showModalBottomSheet<AvatarSource>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => const _AvatarSourceSheet(),
  );
}

/// 调起相机 / 相册并返回图片路径；用户取消返回 null。
Future<String?> pickAvatarImage(AvatarSource source) async {
  if (source == AvatarSource.camera) {
    final status = await Permission.camera.request();
    if (!status.isGranted) {
      throw const AvatarPickException('没有相机权限，请在系统设置中开启后重试');
    }
  }
  final picker = ImagePicker();
  final file = await picker.pickImage(
    source: source == AvatarSource.camera
        ? ImageSource.camera
        : ImageSource.gallery,
    maxWidth: 1080,
    maxHeight: 1080,
    imageQuality: 85,
  );
  return file?.path;
}

/// 把 image_picker / permission_handler 的异常转成用户能看懂的文案。
String avatarPickErrorMessage(Object error) {
  if (error is AvatarPickException) {
    return error.message;
  }
  if (error is PlatformException) {
    switch (error.code) {
      case 'camera_access_denied':
        return '没有相机权限，请在系统设置中开启后重试';
      case 'photo_access_denied':
        return '没有相册权限，请在系统设置中开启后重试';
      case 'camera_not_available':
        return '当前设备没有可用相机';
    }
  }
  return error.toString();
}

// ────────────────────────────────────────────────────────────── 底部弹窗

class _AvatarSourceSheet extends StatelessWidget {
  const _AvatarSourceSheet();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Color(0x330E1726),
            blurRadius: 30,
            offset: Offset(0, -12),
            spreadRadius: -18,
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: _line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                '选择头像',
                style: TextStyle(
                  color: _ink,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 16),
              _OptionRow(
                icon: Icons.photo_camera_rounded,
                iconColor: _brandInk,
                iconBackground: _mint,
                title: '相机',
                subtitle: '拍一张照片作为头像',
                onTap: () => Navigator.of(context).pop(AvatarSource.camera),
              ),
              const SizedBox(height: 10),
              _OptionRow(
                icon: Icons.photo_library_rounded,
                iconColor: _blue,
                iconBackground: _sky,
                title: '图库',
                subtitle: '从相册选择一张照片',
                onTap: () => Navigator.of(context).pop(AvatarSource.gallery),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: TextButton.styleFrom(
                    foregroundColor: _body,
                    minimumSize: const Size.fromHeight(48),
                    backgroundColor: _field,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: const Text(
                    '取消',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.icon,
    required this.iconColor,
    required this.iconBackground,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final Color iconBackground;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          color: _field,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _line),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: iconBackground,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, size: 20, color: iconColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: _ink,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: _hint,
                          fontSize: 11.5,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right, size: 17, color: _hint),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _sky = Color(0xFFEAF2FE);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);
