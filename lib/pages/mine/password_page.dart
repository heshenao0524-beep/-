import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/system/user_api.dart';
import '../../app/modal.dart';
import '../../utils/ui.dart';
import '../../utils/validators.dart';

/// 修改密码：旧密码 / 新密码 / 确认密码。
///
/// 样式与「编辑资料 / 用户偏好 / 应用设置」保持一致：深色 Hero 返回栏 + 浅色底 +
/// 白色表单卡 + 渐变主按钮。
class PasswordPage extends StatefulWidget {
  const PasswordPage({super.key});

  @override
  State<PasswordPage> createState() => _PasswordPageState();
}

class _PasswordPageState extends State<PasswordPage> {
  static const _gutter = 22.0;

  final _formKey = GlobalKey<FormState>();
  final _oldController = TextEditingController();
  final _newController = TextEditingController();
  final _confirmController = TextEditingController();

  bool _oldObscure = true;
  bool _newObscure = true;
  bool _confirmObscure = true;
  bool _isSubmitting = false;

  @override
  void dispose() {
    _oldController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    setState(() => _isSubmitting = true);
    try {
      await UserApi.instance.updateUserPwd(
        oldPassword: _oldController.text,
        newPassword: _newController.text,
      );
      if (mounted) {
        Modal.of(context).msgSuccess('修改成功');
        Navigator.of(context).pop();
      }
    } catch (error, stackTrace) {
      if (mounted) {
        logUiError('修改密码失败', error, stackTrace);
        await Modal.of(context).alertError(error.toString(), title: '修改密码失败');
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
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
            _PageHeader(onBack: () => Navigator.of(context).pop()),
            Expanded(
              child: Form(
                key: _formKey,
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    _gutter,
                    16,
                    _gutter,
                    24 + MediaQuery.paddingOf(context).bottom,
                  ),
                  children: [
                    const _SafetyTip(),
                    const SizedBox(height: 16),
                    _FormCard(
                      children: [
                        _LabeledField(
                          label: '旧密码',
                          child: _buildPasswordField(
                            controller: _oldController,
                            hintText: '请输入当前密码',
                            obscure: _oldObscure,
                            onToggle: () =>
                                setState(() => _oldObscure = !_oldObscure),
                            validator: requiredValidator('旧密码不能为空'),
                            textInputAction: TextInputAction.next,
                          ),
                        ),
                        const SizedBox(height: 20),
                        _LabeledField(
                          label: '新密码',
                          child: _buildPasswordField(
                            controller: _newController,
                            hintText: '请输入新密码（6-20 位）',
                            obscure: _newObscure,
                            onToggle: () =>
                                setState(() => _newObscure = !_newObscure),
                            validator: passwordValidator,
                            textInputAction: TextInputAction.next,
                          ),
                        ),
                        const SizedBox(height: 20),
                        _LabeledField(
                          label: '确认密码',
                          child: _buildPasswordField(
                            controller: _confirmController,
                            hintText: '请再次输入新密码',
                            obscure: _confirmObscure,
                            onToggle: () => setState(
                              () => _confirmObscure = !_confirmObscure,
                            ),
                            validator: (value) {
                              if (value == null || value.isEmpty) {
                                return '确认密码不能为空';
                              }
                              if (value != _newController.text) {
                                return '两次输入的密码不一致';
                              }
                              return null;
                            },
                            textInputAction: TextInputAction.done,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 26),
                    _SubmitButton(
                      submitting: _isSubmitting,
                      onPressed: _isSubmitting ? null : _submit,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPasswordField({
    required TextEditingController controller,
    required String hintText,
    required bool obscure,
    required VoidCallback onToggle,
    required String? Function(String?) validator,
    required TextInputAction textInputAction,
  }) {
    return TextFormField(
      controller: controller,
      cursorColor: _brand,
      obscureText: obscure,
      enableSuggestions: false,
      autocorrect: false,
      textInputAction: textInputAction,
      style: _inputStyle,
      validator: validator,
      decoration: _fieldDecoration(
        hintText,
        suffixIcon: IconButton(
          onPressed: onToggle,
          tooltip: obscure ? '显示密码' : '隐藏密码',
          padding: const EdgeInsets.symmetric(horizontal: 10),
          iconSize: 19,
          icon: Icon(
            obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            color: _hint,
          ),
        ),
      ),
    );
  }

  InputDecoration _fieldDecoration(String hintText, {Widget? suffixIcon}) {
    final radius = BorderRadius.circular(15);
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: color, width: 1.2),
    );
    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(color: _hint, fontSize: 14),
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: _field,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: border(_line),
      enabledBorder: border(_line),
      focusedBorder: border(_brand),
      errorBorder: border(_danger),
      focusedErrorBorder: border(_danger),
      errorStyle: const TextStyle(color: _danger, fontSize: 11.5, height: 1.4),
    );
  }
}

const _inputStyle = TextStyle(
  color: _ink,
  fontSize: 14,
  fontWeight: FontWeight.w600,
);

// ────────────────────────────────────────────────────────────── 深色返回栏

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + 10,
        left: 12,
        right: 22,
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
          const Text(
            '修改密码',
            style: TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 表单

class _SafetyTip extends StatelessWidget {
  const _SafetyTip();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: _mint,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          const Icon(Icons.shield_outlined, size: 18, color: _brandInk),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '为了账号安全，建议定期修改登录密码。',
              style: TextStyle(
                color: _body.withAlpha(230),
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FormCard extends StatelessWidget {
  const _FormCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 22),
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

class _LabeledField extends StatelessWidget {
  const _LabeledField({required this.label, required this.child});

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
                    '确认修改',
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

/// 深色 Hero：与首页 / 我的 / 应用设置保持同一套角度与色阶。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
