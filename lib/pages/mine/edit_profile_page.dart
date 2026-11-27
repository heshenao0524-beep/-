import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/system/user_api.dart';
import '../../app/app_session.dart';
import '../../app/modal.dart';
import '../../utils/ui.dart';
import '../../utils/validators.dart';

/// 编辑资料：用户名称 / 手机号码 / 邮箱 / 用户性别。
///
/// 表单语言与登录 / 注册页保持一致：深色 Hero 返回栏 + 白色资料卡 +
/// 浅灰蓝输入框 + 渐变主按钮；每个字段上方单独一行标签，字段之间留 20 的间距，
/// 不再像旧版那样几个输入框紧贴在一起。
class EditProfilePage extends StatefulWidget {
  const EditProfilePage({super.key, this.profileLoader});

  /// 资料接口，默认走 [UserApi.instance]；预览 / 测试时可以注入假实现。
  final Future<Map<String, dynamic>> Function()? profileLoader;

  @override
  State<EditProfilePage> createState() => _EditProfilePageState();
}

class _EditProfilePageState extends State<EditProfilePage> {
  /// 页面左右留白 22，与其他页面共用同一套栅格。
  static const _gutter = 22.0;

  final _formKey = GlobalKey<FormState>();
  final _nickNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  String _sex = '0';
  Map<String, Object?> _rawUser = const {};
  bool _isLoading = true;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nickNameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final loader = widget.profileLoader ?? UserApi.instance.getUserProfile;
      final response = await loader();
      final user = Map<String, Object?>.from(response['data'] as Map);
      if (!mounted) {
        return;
      }
      setState(() {
        _rawUser = user;
        _nickNameController.text = user['nickName']?.toString() ?? '';
        _phoneController.text = user['phonenumber']?.toString() ?? '';
        _emailController.text = user['email']?.toString() ?? '';
        _sex = user['sex']?.toString() ?? '0';
        _isLoading = false;
      });
    } catch (error, stackTrace) {
      if (mounted) {
        setState(() => _isLoading = false);
        logUiError('加载用户资料失败', error, stackTrace);
        await Modal.of(context).alertError(error.toString(), title: '加载用户资料失败');
      }
    }
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    setState(() => _isSubmitting = true);
    try {
      final user = <String, Object?>{
        ..._rawUser,
        'nickName': _nickNameController.text.trim(),
        'phonenumber': _phoneController.text.trim(),
        'email': _emailController.text.trim(),
        'sex': _sex,
      };
      await UserApi.instance.updateUserProfile(user);
      if (!mounted) {
        return;
      }
      Modal.of(context).msgSuccess('修改成功');
      await AppSessionScope.of(context).refreshInfo();
    } catch (error, stackTrace) {
      if (mounted) {
        logUiError('更新用户资料失败', error, stackTrace);
        await Modal.of(context).alertError(error.toString(), title: '更新用户资料失败');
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
              child: _isLoading
                  ? const _LoadingBody()
                  : Form(
                      key: _formKey,
                      child: ListView(
                        padding: EdgeInsets.fromLTRB(
                          _gutter,
                          20,
                          _gutter,
                          24 + MediaQuery.paddingOf(context).bottom,
                        ),
                        children: [
                          _FormCard(
                            children: [
                              _LabeledField(
                                label: '用户名称',
                                child: TextFormField(
                                  controller: _nickNameController,
                                  cursorColor: _brand,
                                  textInputAction: TextInputAction.next,
                                  style: _inputStyle,
                                  decoration: _fieldDecoration('请输入用户名称'),
                                  validator: requiredValidator('用户名称不能为空'),
                                ),
                              ),
                              const SizedBox(height: 20),
                              _LabeledField(
                                label: '手机号码',
                                child: TextFormField(
                                  controller: _phoneController,
                                  cursorColor: _brand,
                                  keyboardType: TextInputType.phone,
                                  textInputAction: TextInputAction.next,
                                  style: _inputStyle,
                                  decoration: _fieldDecoration('请输入手机号码'),
                                  validator: requiredValidator('手机号码不能为空'),
                                ),
                              ),
                              const SizedBox(height: 20),
                              _LabeledField(
                                label: '邮箱',
                                child: TextFormField(
                                  controller: _emailController,
                                  cursorColor: _brand,
                                  keyboardType: TextInputType.emailAddress,
                                  textInputAction: TextInputAction.done,
                                  style: _inputStyle,
                                  decoration: _fieldDecoration('请输入邮箱地址'),
                                  validator: requiredValidator('邮箱地址不能为空'),
                                ),
                              ),
                              const SizedBox(height: 20),
                              _LabeledField(
                                label: '用户性别',
                                child: _SexSelector(
                                  value: _sex,
                                  onChanged: (value) =>
                                      setState(() => _sex = value),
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

  InputDecoration _fieldDecoration(String hintText) {
    final radius = BorderRadius.circular(15);
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: color, width: 1.2),
    );
    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(color: _hint, fontSize: 14.5),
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
  fontSize: 14.5,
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
            '编辑资料',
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

/// 男 / 女 两选一，选中项用品牌绿描边 + 浅绿底 + 勾选图标。
class _SexSelector extends StatelessWidget {
  const _SexSelector({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  static const _options = [('0', '男'), ('1', '女')];

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < _options.length; i++) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            child: _SexOption(
              label: _options[i].$2,
              selected: _options[i].$1 == value,
              onTap: () => onChanged(_options[i].$1),
            ),
          ),
        ],
      ],
    );
  }
}

class _SexOption extends StatelessWidget {
  const _SexOption({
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
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: selected ? _brand : _line,
            width: selected ? 1.4 : 1.2,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(15),
          child: SizedBox(
            height: 52,
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected) ...[
                    const Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: _brandInk,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: selected ? _brandInk : _body,
                      fontSize: 14.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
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
                    '提交',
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

class _LoadingBody extends StatelessWidget {
  const _LoadingBody();

  @override
  Widget build(BuildContext context) {
    return const Center(child: CircularProgressIndicator(strokeWidth: 2.5));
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

/// 品牌青绿 → 品牌蓝，主按钮与选中态。
const _brandGradient = LinearGradient(
  colors: [_brand, _blue],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

/// 深色 Hero：与首页 / 我的 / 动作详情保持同一套角度与色阶。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
