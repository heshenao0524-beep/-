import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/login_api.dart';
import '../../app/lumi_design.dart';
import '../../app/modal.dart';
import '../../utils/ui.dart';
import '../../utils/validators.dart';

/// 找回密码页：手机号 + 短信验证码（scene=forgot）+ 新密码。
///
/// 重置成功后通过 [Navigator.pop] 返回手机号，由登录页回填账号并提示。
class ForgotPasswordPage extends StatefulWidget {
  const ForgotPasswordPage({super.key, this.initialPhone = ''});

  /// 从登录页带入的手机号，可为空。
  final String initialPhone;

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _phoneController = TextEditingController(
    text: widget.initialPhone,
  );
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();

  Timer? _timer;
  int _countdown = 0;
  bool _isSending = false;
  bool _isSubmitting = false;
  bool _passwordVisible = false;

  @override
  void dispose() {
    _timer?.cancel();
    _phoneController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    final phone = _phoneController.text.trim();
    if (!isPhone(phone)) {
      Modal.of(context).msgWarning('请先填写正确的手机号');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _isSending = true);
    try {
      await LoginApi.instance.sendSmsCode(
        phonenumber: phone,
        scene: SmsScene.forgot,
      );
      if (!mounted) {
        return;
      }
      Modal.of(context).msgSuccess('验证码已发送至 $phone');
      setState(() => _countdown = 60);
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (ticker) {
        if (!mounted || _countdown <= 1) {
          ticker.cancel();
          if (mounted && _countdown != 0) {
            setState(() => _countdown = 0);
          }
          return;
        }
        setState(() => _countdown--);
      });
    } catch (error, stackTrace) {
      logUiError('发送找回密码验证码失败', error, stackTrace);
      if (mounted) {
        Modal.of(context).msgError(error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _isSending = false);
      }
    }
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final form = _formKey.currentState;
    if (form == null || !form.validate()) {
      return;
    }
    final phone = _phoneController.text.trim();
    setState(() => _isSubmitting = true);
    try {
      await LoginApi.instance.forgotPassword(
        phonenumber: phone,
        smsCode: _codeController.text.trim(),
        newPassword: _passwordController.text,
      );
      if (mounted) {
        Navigator.of(context).pop(phone);
      }
    } catch (error, stackTrace) {
      logUiError('重置密码失败', error, stackTrace);
      if (mounted) {
        await Modal.of(context).alertError(error.toString(), title: '重置密码失败');
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: Lumi.canvas,
      appBar: AppBar(title: const Text('找回密码')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
            children: [
              Text(
                '通过注册手机号接收短信验证码，验证后设置新密码。',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.6,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 22),
              TextFormField(
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.next,
                maxLength: 11,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: '手机号',
                  prefixText: '+86   ',
                  counterText: '',
                ),
                validator: (value) => isPhone(value) ? null : '请输入 11 位有效手机号',
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _codeController,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      maxLength: 6,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: '短信验证码',
                        counterText: '',
                      ),
                      validator: (value) =>
                          isSmsCode(value) ? null : '请输入 6 位验证码',
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    height: 56,
                    child: OutlinedButton(
                      onPressed: _countdown > 0 || _isSending
                          ? null
                          : _sendCode,
                      style: OutlinedButton.styleFrom(
                        backgroundColor: Lumi.skyTint,
                        foregroundColor: Lumi.skyTintInk,
                        disabledBackgroundColor: Lumi.subtle,
                        side: BorderSide.none,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        shape: const StadiumBorder(),
                      ),
                      child: Text(
                        _countdown > 0 ? '${_countdown}s' : '获取验证码',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _passwordController,
                obscureText: !_passwordVisible,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: '新密码',
                  helperText: '6~20 位',
                  suffixIcon: IconButton(
                    onPressed: () =>
                        setState(() => _passwordVisible = !_passwordVisible),
                    tooltip: _passwordVisible ? '隐藏密码' : '显示密码',
                    icon: Icon(
                      _passwordVisible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                  ),
                ),
                validator: passwordValidator,
                onFieldSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 28),
              LumiPrimaryButton(
                label: _isSubmitting ? '提交中...' : '重置密码',
                onPressed: _isSubmitting ? null : _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
