import 'package:flutter/material.dart';

import '../../app/modal.dart';
import '../../utils/ui.dart';
import '../../widgets/file_upload.dart';

class FileUploadPage extends StatelessWidget {
  const FileUploadPage({super.key});

  Future<void> _handleUploadError(
    BuildContext context,
    Object error,
    StackTrace stackTrace,
  ) {
    logUiError('上传文件失败', error, stackTrace);
    return Modal.of(context).alertError(error.toString(), title: '上传文件失败');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('上传文件')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('普通上传', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    '文件将上传至服务器，可一次选择多个文件。',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  FileUpload(
                    maxSizeInMb: 5,
                    onUploadError: (error, stackTrace) =>
                        _handleUploadError(context, error, stackTrace),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
