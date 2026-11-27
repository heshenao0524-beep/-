import 'package:flutter/material.dart';

import '../../api/system/user_api.dart';
import '../../app/modal.dart';
import '../../app/app_session.dart';
import '../../utils/ui.dart';
import '../../widgets/avatar_view.dart';
import '../../widgets/file_upload.dart';

class AvatarDialog extends StatefulWidget {
  const AvatarDialog({super.key});

  @override
  State<AvatarDialog> createState() => _AvatarDialogState();
}

class _AvatarDialogState extends State<AvatarDialog> {
  Future<FileUploadItem> _uploadAvatar(String filePath) async {
    try {
      final response = await UserApi.instance.uploadAvatar(
        name: 'avatarfile',
        filePath: filePath,
      );
      final imageUrl = response['imgUrl']?.toString() ?? '';
      if (imageUrl.isEmpty) {
        throw const FormatException('上传头像接口未返回图片地址');
      }

      return FileUploadItem(
        name: response['fileName']?.toString() ?? 'avatar',
        url: imageUrl,
      );
    } catch (error, stackTrace) {
      logUiError('上传头像失败', error, stackTrace);
      rethrow;
    }
  }

  Future<void> _handleUploadError(Object error, StackTrace stackTrace) {
    return Modal.of(context).alertError(error.toString(), title: '上传头像失败');
  }

  void _handleFilesChanged(List<FileUploadItem> files) {
    if (files.isEmpty) {
      return;
    }
    AppSessionScope.of(context).updateAvatar(files.last.url);
    Modal.of(context).msgSuccess('修改成功');
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AvatarView(url: session.avatar, radius: 54),
          const SizedBox(height: 24),
          FileUpload(
            onUpload: _uploadAvatar,
            onChanged: _handleFilesChanged,
            onUploadError: _handleUploadError,
            limit: 1,
            maxSizeInMb: 5,
            allowedExtensions: const ['jpg', 'jpeg', 'png'],
            allowMultiple: false,
            uploadButtonText: '选择头像',
            uploadButtonAlignment: Alignment.center,
          ),
        ],
      ),
    );
  }
}
