import 'package:flutter/material.dart';

class Modal {
  const Modal._(this._context);

  final BuildContext _context;

  static OverlayEntry? _loadingEntry;

  static Modal of(BuildContext context) => Modal._(context);

  void msg(String content) => _showMessage(content);

  void msgError(String content) =>
      _showMessage(content, backgroundColor: const Color(0xFFD93025));

  void msgSuccess(String content) =>
      _showMessage(content, backgroundColor: const Color(0xFF16A34A));

  void msgWarning(String content) =>
      _showMessage(content, backgroundColor: const Color(0xFFD97706));

  Future<void> alert(String content, {String title = '系统提示'}) {
    return _alert(content, title: title);
  }

  Future<void> alertError(String content, {String title = '系统提示'}) {
    return _alert(
      content,
      title: title,
      icon: Icons.error_outline,
      color: const Color(0xFFD93025),
    );
  }

  Future<void> alertSuccess(String content, {String title = '系统提示'}) {
    return _alert(
      content,
      title: title,
      icon: Icons.check_circle_outline,
      color: const Color(0xFF16A34A),
    );
  }

  Future<void> alertWarning(String content, {String title = '系统提示'}) {
    return _alert(
      content,
      title: title,
      icon: Icons.warning_amber_rounded,
      color: const Color(0xFFD97706),
    );
  }

  void notify(String content) => msg(content);

  void notifyError(String content) => msgError(content);

  void notifySuccess(String content) => msgSuccess(content);

  void notifyWarning(String content) => msgWarning(content);

  Future<bool> confirm(
    String content, {
    String title = '系统提示',
    String confirmText = '确定',
  }) async {
    final result = await dialog<bool>(
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirmText),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<String?> prompt(
    String content, {
    String title = '系统提示',
    String initialValue = '',
  }) {
    return dialog<String?>(
      builder: (_) => _PromptDialog(
        title: title,
        content: content,
        initialValue: initialValue,
      ),
    );
  }

  Future<T?> dialog<T>({
    required WidgetBuilder builder,
    bool barrierDismissible = true,
    String? title,
    List<Widget> Function(BuildContext context)? actionsBuilder,
  }) {
    return showDialog<T>(
      context: _context,
      barrierDismissible: barrierDismissible,
      builder: (context) {
        final content = builder(context);
        if (title == null) {
          return content;
        }
        return AlertDialog(
          title: Text(title),
          content: content,
          actions: actionsBuilder?.call(context),
        );
      },
    );
  }

  void loading(String content) {
    closeLoading();
    final overlay = Overlay.of(_context, rootOverlay: true);
    _loadingEntry = OverlayEntry(
      builder: (_) => ColoredBox(
        color: const Color(0xB3000000),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(width: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 240),
                  child: Text(content),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    overlay.insert(_loadingEntry!);
  }

  void closeLoading() {
    _loadingEntry?.remove();
    _loadingEntry = null;
  }

  void _showMessage(String content, {Color? backgroundColor}) {
    ScaffoldMessenger.of(_context).showSnackBar(
      SnackBar(
        content: Text(content),
        behavior: SnackBarBehavior.floating,
        backgroundColor: backgroundColor,
      ),
    );
  }

  Future<void> _alert(
    String content, {
    required String title,
    IconData? icon,
    Color? color,
  }) async {
    await dialog<void>(
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, color: color),
              const SizedBox(width: 12),
            ],
            Expanded(child: Text(content)),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }
}

class _PromptDialog extends StatefulWidget {
  const _PromptDialog({
    required this.title,
    required this.content,
    required this.initialValue,
  });

  final String title;
  final String content;
  final String initialValue;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.content),
          const SizedBox(height: 12),
          TextField(controller: _controller, autofocus: true),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('确定'),
        ),
      ],
    );
  }
}
