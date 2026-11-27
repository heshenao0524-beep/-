import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/user_feedback_api.dart';
import '../../app/modal.dart';
import '../../utils/ui.dart';
import '../../widgets/file_upload.dart';
import 'feedback_list_page.dart';

/// 意见反馈：问题反馈 / 功能建议 / 其他。
///
/// 对接后台 `AppUserFeedbackController`：`POST /app/monitor/feedback`。
/// 截图走 `/common/upload` 上传，提交的是图片地址数组。
class FeedbackPage extends StatefulWidget {
  const FeedbackPage({super.key, this.api});

  /// 反馈接口，默认走 [UserFeedbackApi.instance]；测试时可以注入假实现。
  final UserFeedbackApi? api;

  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  static const _types = [
    ('problem', '问题反馈'),
    ('suggestion', '功能建议'),
    ('other', '其他'),
  ];

  final _contentController = TextEditingController();
  final _contactController = TextEditingController();

  String _type = 'problem';
  List<FileUploadItem> _images = const [];
  Key _uploadKey = UniqueKey();
  bool _submitting = false;

  UserFeedbackApi get _api => widget.api ?? UserFeedbackApi.instance;

  @override
  void dispose() {
    _contentController.dispose();
    _contactController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final content = _contentController.text.trim();
    if (content.isEmpty) {
      Modal.of(context).msgWarning('请填写反馈内容');
      return;
    }
    setState(() => _submitting = true);
    try {
      await _api.submit(
        feedbackType: _type,
        content: content,
        contact: _contactController.text.trim(),
        images: [for (final image in _images) image.url],
      );
      if (!mounted) {
        return;
      }
      Modal.of(context).msgSuccess('反馈已提交，感谢你的反馈');
      setState(() {
        _type = 'problem';
        _contentController.clear();
        _contactController.clear();
        _images = const [];
        _uploadKey = UniqueKey();
      });
    } catch (error, stackTrace) {
      logUiError('提交反馈失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      await Modal.of(context).alertError(error.toString(), title: '提交反馈失败');
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  void _openHistory() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const FeedbackListPage()));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _PageHeader(
              title: '意见反馈',
              onBack: () => Navigator.of(context).pop(),
              onHistory: _openHistory,
            ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  22,
                  16,
                  22,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  _FormCard(
                    children: [
                      _FieldLabel(
                        label: '反馈类型',
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final type in _types)
                              _OptionChip(
                                label: type.$2,
                                selected: _type == type.$1,
                                onTap: () => setState(() => _type = type.$1),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      _FieldLabel(
                        label: '反馈内容',
                        child: TextField(
                          controller: _contentController,
                          cursorColor: _brand,
                          minLines: 4,
                          maxLines: 8,
                          maxLength: 1000,
                          textInputAction: TextInputAction.newline,
                          style: _inputStyle,
                          decoration: _fieldDecoration('请描述你遇到的问题或建议…'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      _FieldLabel(
                        label: '联系方式（选填）',
                        child: TextField(
                          controller: _contactController,
                          cursorColor: _brand,
                          maxLength: 64,
                          textInputAction: TextInputAction.done,
                          style: _inputStyle,
                          decoration: _fieldDecoration(
                            '手机号 / 微信 / 邮箱（选填）',
                          ).copyWith(counterText: ''),
                        ),
                      ),
                      const SizedBox(height: 20),
                      _FieldLabel(
                        label: '截图（选填，最多 9 张）',
                        child: FileUpload(
                          key: _uploadKey,
                          limit: 9,
                          maxSizeInMb: 5,
                          allowedExtensions: const ['jpg', 'jpeg', 'png'],
                          allowMultiple: true,
                          uploadButtonText: '添加截图',
                          onChanged: (files) => setState(() => _images = files),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  _SubmitButton(
                    submitting: _submitting,
                    onPressed: _submitting ? null : _submit,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '提交后可在「我的反馈」查看处理进度与官方回复',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _hint, fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  InputDecoration _fieldDecoration(String hintText) {
    final radius = BorderRadius.circular(15);
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: color, width: 1.2),
    );
    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(color: _hint, fontSize: 14),
      filled: true,
      fillColor: _field,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: border(_line),
      enabledBorder: border(_line),
      focusedBorder: border(_brand),
      errorStyle: const TextStyle(color: _danger, fontSize: 11.5, height: 1.4),
    );
  }
}

const _inputStyle = TextStyle(
  color: _ink,
  fontSize: 14,
  fontWeight: FontWeight.w600,
  height: 1.5,
);

// ────────────────────────────────────────────────────────────── 深色返回栏

class _PageHeader extends StatelessWidget {
  const _PageHeader({
    required this.title,
    required this.onBack,
    required this.onHistory,
  });

  final String title;
  final VoidCallback onBack;
  final VoidCallback onHistory;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + 10,
        left: 12,
        right: 14,
        bottom: 12,
      ),
      decoration: const BoxDecoration(
        gradient: _heroGradient,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Color(0xF20B1424),
            blurRadius: 40,
            offset: Offset(0, 22),
            spreadRadius: -30,
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            color: Colors.white,
            style: IconButton.styleFrom(
              fixedSize: const Size(38, 38),
              padding: EdgeInsets.zero,
              backgroundColor: const Color(0x14FFFFFF),
              side: const BorderSide(color: Color(0x33FFFFFF)),
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              height: 1.2,
            ),
          ),
          const Spacer(),
          TextButton(
            onPressed: onHistory,
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 34),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '我的反馈',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 表单

class _FormCard extends StatelessWidget {
  const _FormCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D0E1726),
            blurRadius: 20,
            offset: Offset(0, 8),
            spreadRadius: -16,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: _ink,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        child,
      ],
    );
  }
}

class _OptionChip extends StatelessWidget {
  const _OptionChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          color: selected ? _mint : _field,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? _brand : _line,
            width: selected ? 1.4 : 1.2,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[
                  const Icon(Icons.check_rounded, size: 14, color: _brandInk),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  style: TextStyle(
                    color: selected ? _brandInk : _body,
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SubmitButton extends StatelessWidget {
  const _SubmitButton({required this.submitting, required this.onPressed});

  final bool submitting;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onPressed == null ? 0.7 : 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: _brandGradient,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
              color: Color(0x5200C48C),
              blurRadius: 28,
              spreadRadius: -14,
              offset: Offset(0, 14),
            ),
          ],
        ),
        child: SizedBox(
          height: 54,
          child: FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.transparent,
              disabledBackgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white,
              elevation: 0,
              shadowColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            child: submitting
                ? const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                      SizedBox(width: 10),
                      Text(
                        '提交中...',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1,
                        ),
                      ),
                    ],
                  )
                : const Text(
                    '提交反馈',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.5,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _danger = Color(0xFFF2495C);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);

/// 品牌青绿 → 品牌蓝，主按钮。
const _brandGradient = LinearGradient(
  colors: [_brand, _blue],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

/// 深色 Hero：与首页 / 我的 / 训练计划保持同一套角度与色阶。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
