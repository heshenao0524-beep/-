import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../app/lumi_design.dart';
import '../api/common_api.dart';

typedef FileUploadRequest = Future<FileUploadItem> Function(String filePath);
typedef FileUploadChanged = void Function(List<FileUploadItem> files);
typedef FileUploadError =
    Future<void> Function(Object error, StackTrace stackTrace);

class FileUploadItem {
  const FileUploadItem({required this.name, required this.url});

  final String name;
  final String url;
}

class FileUpload extends StatefulWidget {
  const FileUpload({
    super.key,
    this.onUpload,
    this.onChanged,
    this.onUploadError,
    this.initialFiles = const [],
    this.limit = 5,
    this.maxSizeInMb = 5,
    this.allowedExtensions = const [],
    this.allowMultiple = true,
    this.disabled = false,
    this.showTip = true,
    this.uploadButtonText = '选取文件',
    this.uploadButtonAlignment = Alignment.centerLeft,
  }) : assert(limit > 0),
       assert(maxSizeInMb == null || maxSizeInMb > 0);

  final FileUploadRequest? onUpload;
  final FileUploadChanged? onChanged;
  final FileUploadError? onUploadError;
  final List<FileUploadItem> initialFiles;
  final int limit;
  final double? maxSizeInMb;
  final List<String> allowedExtensions;
  final bool allowMultiple;
  final bool disabled;
  final bool showTip;
  final String uploadButtonText;
  final AlignmentGeometry uploadButtonAlignment;

  @override
  State<FileUpload> createState() => _FileUploadState();
}

class _FileUploadState extends State<FileUpload> {
  late List<FileUploadItem> _files = List.of(widget.initialFiles);
  bool _isUploading = false;

  @override
  void didUpdateWidget(covariant FileUpload oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialFiles != widget.initialFiles) {
      _files = List.of(widget.initialFiles);
    }
  }

  Future<void> _pickFiles() async {
    final type = widget.allowedExtensions.isEmpty
        ? FileType.any
        : FileType.custom;
    final allowedExtensions = widget.allowedExtensions.isEmpty
        ? null
        : widget.allowedExtensions;
    final canSelectMultiple =
        widget.allowMultiple && widget.limit - _files.length > 1;
    final files = canSelectMultiple
        ? await FilePicker.pickFiles(
            type: type,
            allowedExtensions: allowedExtensions,
          )
        : [
            ?await FilePicker.pickFile(
              type: type,
              allowedExtensions: allowedExtensions,
            ),
          ];
    if (files.isEmpty || !mounted) {
      return;
    }

    final remaining = widget.limit - _files.length;
    if (files.length > remaining) {
      _showError('上传文件数量不能超过 ${widget.limit} 个!');
      return;
    }

    final validFiles = <PlatformFile>[];
    for (final file in files) {
      final validationError = await _validate(file);
      if (validationError != null) {
        _showError(validationError);
        return;
      }
      if (file.path == null) {
        _showError('无法读取所选文件');
        return;
      }
      validFiles.add(file);
    }

    setState(() => _isUploading = true);
    for (final file in validFiles) {
      try {
        final uploadedFile = await _upload(file.path!);
        if (!mounted) {
          return;
        }
        setState(() => _files.add(uploadedFile));
        widget.onChanged?.call(List.unmodifiable(_files));
        if (!mounted) {
          return;
        }
      } catch (error, stackTrace) {
        if (!mounted) {
          return;
        }
        if (widget.onUploadError != null) {
          await widget.onUploadError!(error, stackTrace);
        } else {
          _showError('上传文件失败：$error');
        }
        break;
      }
    }
    if (mounted) {
      setState(() => _isUploading = false);
    }
  }

  Future<String?> _validate(PlatformFile file) async {
    if (file.name.contains(',')) {
      return '文件名不正确，不能包含英文逗号!';
    }
    if (widget.maxSizeInMb != null &&
        await file.length() > widget.maxSizeInMb! * 1024 * 1024) {
      return '上传文件大小不能超过 ${widget.maxSizeInMb} MB!';
    }

    if (widget.allowedExtensions.isEmpty) {
      return null;
    }
    final extension = file.extension?.toLowerCase() ?? '';
    final isAllowed = widget.allowedExtensions.any(
      (item) =>
          item.toLowerCase().replaceFirst(RegExp(r'^\.'), '') == extension,
    );
    return isAllowed
        ? null
        : '文件格式不正确，请上传${widget.allowedExtensions.join("/")}格式文件!';
  }

  Future<FileUploadItem> _upload(String filePath) async {
    if (widget.onUpload != null) {
      return widget.onUpload!(filePath);
    }

    final response = await CommonApi.instance.uploadFile(filePath: filePath);
    final url = response['url']?.toString() ?? '';
    if (url.isEmpty) {
      throw const FormatException('上传接口未返回文件地址');
    }

    return FileUploadItem(
      name:
          response['originalFilename']?.toString() ??
          response['fileName']?.toString() ??
          'file',
      url: url,
    );
  }

  void _remove(int index) {
    setState(() => _files.removeAt(index));
    widget.onChanged?.call(List.unmodifiable(_files));
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Lumi.danger,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canPick =
        !widget.disabled && !_isUploading && _files.length < widget.limit;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: widget.uploadButtonAlignment,
          child: OutlinedButton.icon(
            onPressed: canPick ? _pickFiles : null,
            icon: _isUploading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.upload_file_outlined),
            label: Text(_isUploading ? '正在上传...' : widget.uploadButtonText),
          ),
        ),
        if (widget.showTip && !widget.disabled) ...[
          const SizedBox(height: 8),
          Text(
            _tipText,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: Lumi.inkSecondary),
          ),
        ],
        if (_files.isNotEmpty) ...[
          const SizedBox(height: 12),
          ..._files.asMap().entries.map(
            (entry) => _UploadedFileTile(
              item: entry.value,
              onDelete: widget.disabled ? null : () => _remove(entry.key),
            ),
          ),
        ],
      ],
    );
  }

  String get _tipText {
    final constraints = <String>[];
    if (widget.maxSizeInMb != null) {
      constraints.add('大小不超过 ${widget.maxSizeInMb}MB');
    }
    if (widget.allowedExtensions.isNotEmpty) {
      constraints.add('格式为 ${widget.allowedExtensions.join("/")}');
    }
    return constraints.isEmpty ? '' : '请上传${constraints.join('，')}的文件';
  }
}

class _UploadedFileTile extends StatelessWidget {
  const _UploadedFileTile({required this.item, this.onDelete});

  final FileUploadItem item;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        dense: true,
        leading: const Icon(Icons.description_outlined),
        title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: onDelete == null
            ? null
            : IconButton(
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline),
                tooltip: '删除',
              ),
      ),
    );
  }
}
