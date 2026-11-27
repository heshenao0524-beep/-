import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/login_api.dart';
import '../../api/system/dict/dict_service.dart';
import '../../app/app_config.dart';
import '../../app/app_session.dart';
import '../../app/cache.dart';
import '../../app/modal.dart';
import '../../utils/ui.dart';
import '../../utils/validators.dart';
import '../common/web_link_page.dart';
import '../onboarding/onboarding_page.dart';
import '../shell/main_shell.dart';
import 'forgot_password_page.dart';

// 登录 / 注册页配色，取自设计稿 ai-fitness-auth-mobile.html。
const _brandGreen = Color(0xFF00C48C);
const _brandBlue = Color(0xFF2E7CF6);
const _cardColor = Color(0xFFFFFFFF);
const _titleColor = Color(0xFF0E1726);
const _bodyColor = Color(0xFF5A6B85);
const _hintColor = Color(0xFF97A5BB);
const _lineColor = Color(0xFFE6EBF3);
const _fieldColor = Color(0xFFF6F8FC);
const _dangerColor = Color(0xFFF2495C);
const _warningColor = Color(0xFFFFA53C);
const _successColor = Color(0xFF7BD389);

const _brandGradient = LinearGradient(
  colors: [_brandGreen, _brandBlue],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238)],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

const _headlineGradient = LinearGradient(
  colors: [Color(0xFF00C48C), Color(0xFF7BE7C7), Color(0xFF6FA8FF)],
);

/// 渐变标题文字的着色器只创建一次，避免每次 build 都新建 Paint / Shader。
final _headlineShaderPaint = Paint()
  ..shader = _headlineGradient.createShader(const Rect.fromLTWH(0, 0, 320, 40));

/// 密码强度四档文案，下标即 [passwordScore] 的返回值。
const _strengthLabels = <String>[
  '密码强度：—',
  '密码强度：弱',
  '密码强度：中',
  '密码强度：较强',
  '密码强度：很强',
];

const _strengthColors = <Color>[
  _hintColor,
  _dangerColor,
  _warningColor,
  _successColor,
  _brandGreen,
];

const _overlayStyle = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarColor: _cardColor,
  systemNavigationBarIconBrightness: Brightness.dark,
);

/// 登录 / 注册页。
///
/// 顶部品牌区 + 底部白色卡片：卡片内通过分段控件在登录与注册之间切换；
/// 注册只采集账号信息，成功后进入问卷页继续采集训练资料。
///
/// 接口对接后台 AppSysLoginController（/app/login、/app/smsCode、/app/smsLogin、
/// /app/register、/app/forgotPassword）。
class AuthPage extends StatefulWidget {
  const AuthPage({super.key, this.initialPhone = ''});

  /// 从注册问卷返回登录时带上的手机号。
  final String initialPhone;

  @override
  State<AuthPage> createState() => _AuthPageState();
}

/// 卡片内展示的三种内容。
enum _AuthView { login, register, profile }

/// 登录方式：短信验证码 / 账号密码。
enum _LoginMode { code, password }

class _AuthPageState extends State<AuthPage>
    with SingleTickerProviderStateMixin {
  static const _rememberedPhoneKey = 'auth.remembered_phone';
  static const _rememberedPasswordKey = 'auth.remembered_password';

  final _loginFormKey = GlobalKey<FormState>();
  final _registerFormKey = GlobalKey<FormState>();
  final _profileFormKey = GlobalKey<FormState>();

  final _loginPhoneController = TextEditingController();
  final _loginCodeController = TextEditingController();
  final _loginPasswordController = TextEditingController();

  final _registerPhoneController = TextEditingController();
  final _registerCodeController = TextEditingController();
  final _registerPasswordController = TextEditingController();

  final _nicknameController = TextEditingController();
  final _heightController = TextEditingController();
  final _weightController = TextEditingController();

  _AuthView _view = _AuthView.login;
  _LoginMode _loginMode = _LoginMode.code;

  /// 横向滑轨动画控制器：驱动内容区在 login/register/profile 三页之间平移，
  /// value 即当前停靠的页序号（login=0 / register=1 / profile=2）。
  late final AnimationController _trackController;

  bool _loginPasswordVisible = false;
  bool _registerPasswordVisible = false;
  bool _agreed = false;

  /// 密码登录默认记住账号密码；取消勾选会清掉本地保存。
  bool _rememberCredentials = true;

  bool _isSubmitting = false;
  bool _isSendingCode = false;

  /// 密码强度、验证码倒计时都会高频变化（每次按键 / 每秒一次），
  /// 用 ValueNotifier 驱动局部重建，避免它们触发整页 setState。
  final _passwordScore = ValueNotifier<int>(0);
  final _loginCountdown = ValueNotifier<int>(0);
  final _registerCountdown = ValueNotifier<int>(0);

  String? _goal;
  String? _level;

  /// 训练画像选项来自后台字典（training_goal / training_experience）。
  List<String> _goalOptions = const <String>[];
  List<String> _experienceOptions = const <String>[];
  bool _dictLoading = true;
  bool _dictFailed = false;

  Timer? _loginTimer;
  Timer? _registerTimer;

  late final TapGestureRecognizer _agreementTap = TapGestureRecognizer()
    ..onTap = () => _openAgreement(AppConfig.agreements[1]);
  late final TapGestureRecognizer _privacyTap = TapGestureRecognizer()
    ..onTap = () => _openAgreement(AppConfig.agreements[0]);

  @override
  void initState() {
    super.initState();
    if (widget.initialPhone.isNotEmpty) {
      _loginPhoneController.text = widget.initialPhone;
    } else {
      unawaited(_restoreRememberedCredentials());
    }
    _trackController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: _view.index.toDouble(),
      lowerBound: 0,
      upperBound: (_AuthView.values.length - 1).toDouble(),
    );
  }

  /// 读取本地保存的账号密码；有记录时直接切到密码登录并回填。
  Future<void> _restoreRememberedCredentials() async {
    try {
      final phone = (await Cache.local.get(_rememberedPhoneKey) ?? '').trim();
      final password = await Cache.local.get(_rememberedPasswordKey) ?? '';
      if (!mounted || phone.isEmpty || password.isEmpty) {
        return;
      }
      if (_loginPhoneController.text.isNotEmpty ||
          _loginPasswordController.text.isNotEmpty) {
        return;
      }
      setState(() {
        _loginPhoneController.text = phone;
        _loginPasswordController.text = password;
        _loginMode = _LoginMode.password;
        _rememberCredentials = true;
      });
    } catch (_) {
      // 本地存储不可用（例如单元测试）时静默跳过。
    }
  }

  Future<void> _persistRememberedCredentials() async {
    try {
      if (_rememberCredentials) {
        await Cache.local.set(
          _rememberedPhoneKey,
          _loginPhoneController.text.trim(),
        );
        await Cache.local.set(
          _rememberedPasswordKey,
          _loginPasswordController.text,
        );
      } else {
        await _clearRememberedCredentials();
      }
    } catch (_) {
      // 保存失败不影响本次登录。
    }
  }

  Future<void> _clearRememberedCredentials() async {
    try {
      await Cache.local.remove(_rememberedPhoneKey);
      await Cache.local.remove(_rememberedPasswordKey);
    } catch (_) {
      // 本地存储不可用时忽略。
    }
  }

  void _setRememberCredentials(bool value) {
    setState(() => _rememberCredentials = value);
    if (!value) {
      unawaited(_clearRememberedCredentials());
    }
  }

  @override
  void dispose() {
    _trackController.dispose();
    _passwordScore.dispose();
    _loginCountdown.dispose();
    _registerCountdown.dispose();
    _loginTimer?.cancel();
    _registerTimer?.cancel();
    _agreementTap.dispose();
    _privacyTap.dispose();
    for (final controller in [
      _loginPhoneController,
      _loginCodeController,
      _loginPasswordController,
      _registerPhoneController,
      _registerCodeController,
      _registerPasswordController,
      _nicknameController,
      _heightController,
      _weightController,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  // ======================= 通用交互 =======================

  void _goView(_AuthView view) {
    if (_view == view) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _view = view);
    // 平滑地把横向滑轨滚到目标页，缓动曲线与设计稿的 .track 过渡一致。
    _trackController.animateTo(
      view.index.toDouble(),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeInOutCubic,
    );
  }

  /// 加载注册第三步「训练画像」的字典选项。
  Future<void> _loadProfileDicts({bool refresh = false}) async {
    if (refresh) {
      setState(() {
        _dictLoading = true;
        _dictFailed = false;
      });
    }
    final results = await Future.wait([
      _loadDictLabels('training_goal', refresh: refresh),
      _loadDictLabels('training_experience', refresh: refresh),
    ]);
    if (!mounted) {
      return;
    }
    setState(() {
      _goalOptions = results[0];
      _experienceOptions = results[1];
      if (_goal != null && !_goalOptions.contains(_goal)) {
        _goal = null;
      }
      if (_level != null && !_experienceOptions.contains(_level)) {
        _level = null;
      }
      _dictLoading = false;
      _dictFailed = _goalOptions.isEmpty && _experienceOptions.isEmpty;
    });
  }

  /// 单个字典类型转成 label 列表；失败时返回空列表，保证其它字典仍可用。
  Future<List<String>> _loadDictLabels(
    String dictType, {
    bool refresh = false,
  }) async {
    try {
      final items = await DictService.instance.load(dictType, refresh: refresh);
      return items.map((item) => item.label).toList(growable: false);
    } catch (error, stackTrace) {
      logUiError('加载字典 $dictType 失败', error, stackTrace);
      return const <String>[];
    }
  }

  void _openAgreement(Agreement agreement) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebLinkPage(title: agreement.title, url: agreement.url),
      ),
    );
  }

  /// 分段控件回调：0 = 登录，1 = 注册（总是回到第一步）。
  void _onSegmentChanged(int index) {
    _goView(index == 0 ? _AuthView.login : _AuthView.register);
  }

  /// 启动 60 秒重发倒计时；登录与注册各自独立计时。
  void _startCountdown({required bool login}) {
    final countdown = login ? _loginCountdown : _registerCountdown;
    (login ? _loginTimer : _registerTimer)?.cancel();
    countdown.value = 60;
    // 每秒只更新对应按钮的数字，不触发整页重建。
    final timer = Timer.periodic(const Duration(seconds: 1), (ticker) {
      if (!mounted || countdown.value <= 0) {
        ticker.cancel();
        return;
      }
      countdown.value = countdown.value - 1;
      if (countdown.value <= 0) {
        ticker.cancel();
      }
    });
    if (login) {
      _loginTimer = timer;
    } else {
      _registerTimer = timer;
    }
  }

  // ======================= 登录 =======================

  void _switchLoginMode(_LoginMode mode) {
    if (_loginMode == mode) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _loginMode = mode);
  }

  /// 发送短信验证码（POST /app/smsCode），成功返回 true。
  Future<bool> _requestSmsCode(String phone, SmsScene scene) async {
    if (_isSendingCode) {
      return false;
    }
    setState(() => _isSendingCode = true);
    try {
      await LoginApi.instance.sendSmsCode(phonenumber: phone, scene: scene);
      if (mounted) {
        Modal.of(context).msgSuccess('验证码已发送至 $phone');
      }
      return true;
    } catch (error, stackTrace) {
      logUiError('发送短信验证码失败', error, stackTrace);
      if (mounted) {
        Modal.of(context).msgError(error.toString());
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _isSendingCode = false);
      }
    }
  }

  Future<void> _sendLoginCode() async {
    final phone = _loginPhoneController.text.trim();
    if (!isPhone(phone)) {
      Modal.of(context).msgWarning('请先填写正确的手机号');
      return;
    }
    FocusScope.of(context).unfocus();
    if (await _requestSmsCode(phone, SmsScene.login) && mounted) {
      _startCountdown(login: true);
    }
  }

  Future<void> _forgotPassword() async {
    FocusScope.of(context).unfocus();
    final phone = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) =>
            ForgotPasswordPage(initialPhone: _loginPhoneController.text.trim()),
      ),
    );
    if (phone == null || !mounted) {
      return;
    }
    _loginPhoneController.text = phone;
    _loginPasswordController.clear();
    await _clearRememberedCredentials();
    if (!mounted) return;
    Modal.of(context).msgSuccess('密码重置成功，请使用新密码登录');
  }

  Future<void> _submitLogin() async {
    FocusScope.of(context).unfocus();
    final form = _loginFormKey.currentState;
    if (form == null || !form.validate()) {
      return;
    }

    setState(() => _isSubmitting = true);
    final session = AppSessionScope.of(context);
    final phone = _loginPhoneController.text.trim();
    final password = _loginPasswordController.text;
    try {
      if (_loginMode == _LoginMode.code) {
        await session.smsLogin(
          phonenumber: phone,
          smsCode: _loginCodeController.text.trim(),
        );
      } else {
        await session.login(username: phone, password: password);
      }
      if (_loginMode == _LoginMode.password) {
        await _persistRememberedCredentials();
      }
      if (!mounted) {
        return;
      }
      Modal.of(context).msgSuccess('登录成功');
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const MainShell()),
      );
    } catch (error, stackTrace) {
      if (mounted) {
        logUiError('登录失败', error, stackTrace);
        await Modal.of(context).alertError(error.toString(), title: '登录失败');
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  // ======================= 注册 =======================

  void _onRegisterPasswordChanged(String value) {
    // ValueNotifier 自带相等判断，强度没变化时不会触发重建。
    _passwordScore.value = passwordScore(value);
  }

  Future<void> _sendRegisterCode() async {
    final phone = _registerPhoneController.text.trim();
    if (!isPhone(phone)) {
      Modal.of(context).msgWarning('请先填写正确的手机号');
      return;
    }
    FocusScope.of(context).unfocus();
    if (await _requestSmsCode(phone, SmsScene.register) && mounted) {
      _startCountdown(login: false);
    }
  }

  Future<void> _nextRegisterStep() async {
    FocusScope.of(context).unfocus();
    final form = _registerFormKey.currentState;
    if (form == null || !form.validate()) {
      return;
    }
    if (!_agreed) {
      Modal.of(context).msgWarning('请先勾选同意用户协议');
      return;
    }

    final phone = _registerPhoneController.text.trim();
    final password = _registerPasswordController.text;
    setState(() => _isSubmitting = true);
    try {
      // 账号信息先注册，训练资料全部放到注册后的问卷里采集。
      await LoginApi.instance.register(
        phonenumber: phone,
        smsCode: _registerCodeController.text.trim(),
        password: password,
        confirmPassword: password,
        username: phone,
      );
      if (!mounted) {
        return;
      }
      // 问卷的基础资料要写回 sys_user，注册后先自动登录拿 token。
      try {
        await AppSessionScope.of(
          context,
        ).login(username: phone, password: password);
      } catch (error, stackTrace) {
        logUiError('注册后自动登录失败', error, stackTrace);
      }
      if (!mounted) {
        return;
      }
      _loginPhoneController.text = phone;
      _registerCodeController.clear();
      _registerPasswordController.clear();
      _passwordScore.value = 0;
      _goView(_AuthView.login);
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => OnboardingPage(phone: phone)),
      );
    } catch (error, stackTrace) {
      if (mounted) {
        logUiError('注册失败', error, stackTrace);
        await Modal.of(context).alertError(error.toString(), title: '注册失败');
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _submitRegister() async {
    FocusScope.of(context).unfocus();
    final form = _profileFormKey.currentState;
    if (form == null || !form.validate()) {
      return;
    }
    if (_goal == null) {
      Modal.of(context).msgWarning('请选择训练目标');
      return;
    }
    if (_level == null) {
      Modal.of(context).msgWarning('请选择训练经验');
      return;
    }
    if (!_agreed) {
      Modal.of(context).msgWarning('请先勾选同意用户协议');
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final phone = _registerPhoneController.text.trim();
      final password = _registerPasswordController.text;
      // 注册页训练画像随注册接口一并提交，后台保存到 user_preferences 并同步昵称。
      // 账号直接使用手机号，保证注册后可以「手机号 + 密码」登录。
      final preferences = <String, Object?>{
        'nickName': _nicknameController.text.trim(),
        if (_goal != null) 'goalType': _goal,
        if (_level != null) 'trainingExperience': _level,
      };
      // 身高/体重待身体数据接口补充后再提交；训练经验写入 user_preferences.training_experience。
      await LoginApi.instance.register(
        phonenumber: phone,
        smsCode: _registerCodeController.text.trim(),
        password: password,
        confirmPassword: password,
        username: phone,
        preferences: preferences,
      );
      if (!mounted) {
        return;
      }
      _loginPhoneController.text = phone;
      _registerCodeController.clear();
      _registerPasswordController.clear();
      _passwordScore.value = 0;
      _goView(_AuthView.login);
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OnboardingPage(
            phone: phone,
            initialNickname: _nicknameController.text.trim(),
            initialHeightText: _heightController.text.trim(),
            initialWeightText: _weightController.text.trim(),
            initialGoal: _goal,
            initialExperience: _level,
          ),
        ),
      );
    } catch (error, stackTrace) {
      if (mounted) {
        logUiError('注册失败', error, stackTrace);
        await Modal.of(context).alertError(error.toString(), title: '注册失败');
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  // ======================= 构建 =======================

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _overlayStyle,
      child: Scaffold(
        backgroundColor: _cardColor,
        body: Column(
          children: [
            // 键盘高度只在 _HeroPanel 内部读取：键盘弹出/收起时只有品牌区重建，
            // 不会连带把登录、注册、画像三页整棵子树重建一遍。
            _HeroPanel(
              builder: (context, compact) =>
                  _buildHero(context, compact: compact),
            ),
            // 卡片上移 30，盖住品牌区底部形成圆角衔接，与设计稿一致。
            Expanded(
              child: Transform.translate(
                offset: const Offset(0, -30),
                child: RepaintBoundary(child: _buildCard(context)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHero(BuildContext context, {bool compact = false}) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + (compact ? 10 : 18),
        24,
        compact ? 16 : 56,
      ),
      decoration: const BoxDecoration(gradient: _heroGradient),
      child: compact
          ? _buildBrandRow()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildBrandRow(),
                const SizedBox(height: 26),
                Text.rich(
                  TextSpan(
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 27,
                      height: 1.35,
                      fontWeight: FontWeight.w800,
                    ),
                    children: [
                      const TextSpan(text: '让每一次发力\n都被 '),
                      TextSpan(
                        text: 'AI 看见',
                        style: TextStyle(foreground: _headlineShaderPaint),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  '摄像头即教练，实时纠正 30+ 动作轨迹',
                  style: TextStyle(
                    color: Color(0xA8FFFFFF),
                    fontSize: 13,
                    height: 1.7,
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final badge in const [
                      '🎥 AI 动作识别',
                      '👥 128 万人在练',
                      '⭐ 4.8 分',
                    ])
                      _buildBadge(badge),
                  ],
                ),
              ],
            ),
    );
  }

  Widget _buildBrandRow() {
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            gradient: _brandGradient,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(
            Icons.fitness_center,
            size: 18,
            color: Colors.white,
          ),
        ),
        const SizedBox(width: 9),
        const Text(
          'FitMind AI',
          style: TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }

  Widget _buildBadge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 11.5),
      ),
    );
  }

  Widget _buildCard(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
        boxShadow: [
          BoxShadow(
            color: Color(0x33080E1A),
            blurRadius: 40,
            spreadRadius: -18,
            offset: Offset(0, -14),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: _lineColor,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: _AuthSegment(
              activeIndex: _view == _AuthView.login ? 0 : 1,
              onChanged: _onSegmentChanged,
            ),
          ),
          const SizedBox(height: 20),
          // 横向滑轨：三页等宽并排，整体左右平移，单页内部各自滚动，
          // 对应设计稿 .pages/.track 的结构。
          Expanded(child: _buildPagesTrack(context)),
        ],
      ),
    );
  }

  /// 横向滑轨：宽度 = 页数 × 视口宽，随 [_trackController] 平移。
  Widget _buildPagesTrack(BuildContext context) {
    // Scaffold 已随键盘收缩 body，这里只补底部安全区，避免重复叠加键盘高度。
    final pageBottomInset = MediaQuery.paddingOf(context).bottom;
    // 三页只在真正 build 时构造一次。键盘弹出会让 body 高度变化、LayoutBuilder
    // 重新执行 builder，但传下去的仍是同一批 Widget 实例，子树不会重建。
    final pages = <Widget>[
      _buildPage(_buildLoginView(), pageBottomInset),
      _buildPage(_buildRegisterView(), pageBottomInset),
      _buildPage(_buildProfileView(), pageBottomInset),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final pageWidth = constraints.maxWidth;
          return ClipRect(
            child: AnimatedBuilder(
              animation: _trackController,
              builder: (context, _) {
                // Transform 必须包在 OverflowBox 里面：OverflowBox 自身只有一屏宽，
                // 变形放在外层会让滑出屏幕的页签失去命中测试（按钮点不动）。
                return OverflowBox(
                  minWidth: pageWidth * pages.length,
                  maxWidth: pageWidth * pages.length,
                  alignment: Alignment.centerLeft,
                  child: Transform.translate(
                    offset: Offset(-_trackController.value * pageWidth, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final page in pages)
                          SizedBox(width: pageWidth, child: page),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  /// 单页：顶部对齐、内部可滚动，底部留出安全区 / 键盘间距。
  ///
  /// 顶部留白给首个输入框的浮动标签：输入后标签会上浮到边框线上，
  /// 若紧贴滚动区顶边会被裁掉上半截（注册页「账号（手机号）」）。
  Widget _buildPage(Widget child, double bottomInset) {
    return SingleChildScrollView(
      padding: EdgeInsets.only(top: 10, bottom: bottomInset + 24),
      physics: const ClampingScrollPhysics(),
      child: child,
    );
  }

  // ======================= 登录内容 =======================

  Widget _buildLoginView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _buildLoginModeTab('验证码登录', _LoginMode.code),
            const SizedBox(width: 24),
            _buildLoginModeTab('密码登录', _LoginMode.password),
          ],
        ),
        const SizedBox(height: 20),
        Form(
          key: _loginFormKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildPhoneField(_loginPhoneController, label: '手机号'),
              const SizedBox(height: 15),
              if (_loginMode == _LoginMode.code) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _buildCodeField(_loginCodeController, '短信验证码'),
                    ),
                    const SizedBox(width: 8),
                    _buildCodeButton(
                      countdown: _loginCountdown,
                      onSend: _sendLoginCode,
                    ),
                  ],
                ),
                const SizedBox(height: 26),
              ] else ...[
                _buildPasswordField(
                  controller: _loginPasswordController,
                  visible: _loginPasswordVisible,
                  onToggle: () => setState(
                    () => _loginPasswordVisible = !_loginPasswordVisible,
                  ),
                  validator: (value) =>
                      value == null || value.isEmpty ? '请输入密码' : null,
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: Checkbox(
                        value: _rememberCredentials,
                        onChanged: (value) =>
                            _setRememberCredentials(value ?? false),
                        activeColor: _brandGreen,
                        side: const BorderSide(color: _lineColor, width: 1.5),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(6),
                        ),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () =>
                          _setRememberCredentials(!_rememberCredentials),
                      child: const Text(
                        '记住账号密码',
                        style: TextStyle(fontSize: 12.5, color: _bodyColor),
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _forgotPassword,
                      style: TextButton.styleFrom(
                        foregroundColor: _bodyColor,
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        '忘记密码？',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              _buildPrimaryButton(label: '登 录', onPressed: _submitLogin),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _buildFootnote('还没有账号？', '立即注册', () => _goView(_AuthView.register)),
      ],
    );
  }

  Widget _buildLoginModeTab(String label, _LoginMode mode) {
    final active = _loginMode == mode;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _switchLoginMode(mode),
      child: IntrinsicWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: active ? _titleColor : _hintColor,
              ),
            ),
            const SizedBox(height: 8),
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              height: 3,
              decoration: BoxDecoration(
                gradient: active ? _brandGradient : null,
                color: active ? null : Colors.transparent,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ======================= 注册内容 =======================

  Widget _buildRegisterView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Form(
          key: _registerFormKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildPhoneField(_registerPhoneController, label: '账号（手机号）'),
              const SizedBox(height: 15),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _buildCodeField(_registerCodeController, '验证码'),
                  ),
                  const SizedBox(width: 8),
                  _buildCodeButton(
                    countdown: _registerCountdown,
                    onSend: _sendRegisterCode,
                  ),
                ],
              ),
              const SizedBox(height: 15),
              _buildPasswordField(
                controller: _registerPasswordController,
                visible: _registerPasswordVisible,
                onToggle: () => setState(
                  () => _registerPasswordVisible = !_registerPasswordVisible,
                ),
                validator: (value) =>
                    isStrongPassword(value) && value!.length <= 20
                    ? null
                    : '8~20 位，含字母和数字',
                onChanged: _onRegisterPasswordChanged,
              ),
              const SizedBox(height: 12),
              _buildPasswordStrength(),
              const SizedBox(height: 22),
              _buildAgreement(),
              const SizedBox(height: 4),
              _buildPrimaryButton(
                label: '下一步 · 基础资料',
                onPressed: _nextRegisterStep,
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _buildFootnote('已有账号？', '直接登录', () => _goView(_AuthView.login)),
      ],
    );
  }

  /// 密码强度条：只在强度变化时重建自身。
  Widget _buildPasswordStrength() {
    return ValueListenableBuilder<int>(
      valueListenable: _passwordScore,
      builder: (context, score, _) {
        final activeColor = _strengthColors[score];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                for (var index = 0; index < 4; index++)
                  Expanded(
                    child: Container(
                      margin: EdgeInsets.only(right: index < 3 ? 5 : 0),
                      height: 4,
                      decoration: BoxDecoration(
                        color: score > 0 && index < score
                            ? activeColor
                            : _lineColor,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _strengthLabels[score],
              style: TextStyle(fontSize: 11.5, color: activeColor),
            ),
          ],
        );
      },
    );
  }

  // ======================= 注册第二步：训练画像 =======================

  Widget _buildProfileView() {
    return Form(
      key: _profileFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _nicknameController,
            cursorColor: _brandGreen,
            maxLength: 16,
            textInputAction: TextInputAction.next,
            decoration: _fieldDecoration('昵称'),
            validator: (value) =>
                value == null || value.trim().isEmpty ? '请填写昵称' : null,
          ),
          const SizedBox(height: 15),
          Row(
            children: [
              Expanded(
                child: _buildNumberField(
                  controller: _heightController,
                  label: '身高 (cm)',
                  min: 120,
                  max: 220,
                  errorText: '120 ~ 220',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildNumberField(
                  controller: _weightController,
                  label: '体重 (kg)',
                  min: 30,
                  max: 200,
                  errorText: '30 ~ 200',
                  decimal: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          _buildChoiceGroup(
            title: '训练目标',
            aiTag: true,
            options: _goalOptions,
            selected: _goal,
            onSelected: (value) => setState(() => _goal = value),
          ),
          _buildChoiceGroup(
            title: '训练经验',
            options: _experienceOptions,
            selected: _level,
            onSelected: (value) => setState(() => _level = value),
          ),
          if (_dictLoading)
            const Padding(
              padding: EdgeInsets.only(bottom: 14),
              child: Text(
                '训练选项加载中…',
                style: TextStyle(fontSize: 12, color: _hintColor),
              ),
            )
          else if (_dictFailed)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: GestureDetector(
                onTap: () => _loadProfileDicts(refresh: true),
                child: const Text(
                  '训练选项加载失败，点击重试',
                  style: TextStyle(
                    fontSize: 12,
                    color: _dangerColor,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ),
          _buildAgreement(),
          Row(
            children: [
              SizedBox(
                width: 100,
                height: 54,
                child: OutlinedButton(
                  onPressed: _isSubmitting
                      ? null
                      : () => _goView(_AuthView.register),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _titleColor,
                    side: const BorderSide(color: _lineColor, width: 1.5),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: const Text(
                    '上一步',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: _buildPrimaryButton(
                  label: '完成注册',
                  onPressed: _submitRegister,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildChoiceGroup({
    required String title,
    required List<String> options,
    required String? selected,
    required ValueChanged<String> onSelected,
    bool aiTag = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _bodyColor,
                ),
              ),
              if (aiTag) ...[
                const SizedBox(width: 7),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    gradient: _brandGradient,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    'AI 关键输入',
                    style: TextStyle(
                      fontSize: 10,
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 9,
            runSpacing: 9,
            children: [
              for (final option in options)
                ChoiceChip(
                  label: Text(option),
                  selected: selected == option,
                  onSelected: (_) => onSelected(option),
                  showCheckmark: false,
                  selectedColor: _brandGreen.withValues(alpha: 0.12),
                  backgroundColor: _fieldColor,
                  side: BorderSide(
                    color: selected == option ? _brandGreen : _lineColor,
                    width: 1.5,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  labelStyle: TextStyle(
                    fontSize: 13.5,
                    color: selected == option ? _brandGreen : _bodyColor,
                    fontWeight: selected == option
                        ? FontWeight.w700
                        : FontWeight.w400,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAgreement() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: Checkbox(
              value: _agreed,
              onChanged: (value) => setState(() => _agreed = value ?? false),
              activeColor: _brandGreen,
              side: const BorderSide(color: _lineColor, width: 1.5),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.7,
                  color: _hintColor,
                ),
                children: [
                  const TextSpan(text: '我已阅读并同意 '),
                  TextSpan(
                    text: '《用户协议》',
                    style: const TextStyle(color: _brandBlue),
                    recognizer: _agreementTap,
                  ),
                  const TextSpan(text: ' 与 '),
                  TextSpan(
                    text: '《隐私政策》',
                    style: const TextStyle(color: _brandBlue),
                    recognizer: _privacyTap,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ======================= 公共控件 =======================

  Widget _buildPhoneField(
    TextEditingController controller, {
    required String label,
  }) {
    return TextFormField(
      controller: controller,
      cursorColor: _brandGreen,
      keyboardType: TextInputType.phone,
      textInputAction: TextInputAction.next,
      maxLength: 11,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: _fieldDecoration(label, prefixText: '+86   '),
      validator: (value) => isPhone(value) ? null : '请输入 11 位有效手机号',
    );
  }

  Widget _buildCodeField(TextEditingController controller, String label) {
    return TextFormField(
      controller: controller,
      cursorColor: _brandGreen,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.next,
      maxLength: 6,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: _fieldDecoration(label),
      validator: (value) => isSmsCode(value) ? null : '请输入 6 位验证码',
    );
  }

  Widget _buildPasswordField({
    required TextEditingController controller,
    required bool visible,
    required VoidCallback onToggle,
    required String? Function(String?) validator,
    String label = '密码',
    ValueChanged<String>? onChanged,
  }) {
    return TextFormField(
      controller: controller,
      cursorColor: _brandGreen,
      obscureText: !visible,
      textInputAction: TextInputAction.done,
      decoration: _fieldDecoration(
        label,
        suffixIcon: IconButton(
          onPressed: onToggle,
          tooltip: visible ? '隐藏密码' : '显示密码',
          padding: const EdgeInsets.symmetric(horizontal: 8),
          iconSize: 20,
          icon: Icon(
            visible ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            color: _hintColor,
          ),
        ),
      ),
      validator: validator,
      onChanged: onChanged,
    );
  }

  Widget _buildNumberField({
    required TextEditingController controller,
    required String label,
    required int min,
    required int max,
    required String errorText,
    bool decimal = false,
  }) {
    return TextFormField(
      controller: controller,
      cursorColor: _brandGreen,
      keyboardType: decimal
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.number,
      textInputAction: TextInputAction.next,
      maxLength: decimal ? 5 : 3,
      inputFormatters: [
        if (decimal)
          FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,1}'))
        else
          FilteringTextInputFormatter.digitsOnly,
      ],
      decoration: _fieldDecoration(label),
      validator: (value) {
        final number = double.tryParse(value?.trim() ?? '');
        if (number == null || number < min || number > max) {
          return errorText;
        }
        return null;
      },
    );
  }

  /// 验证码按钮：倒计时只在按钮内部重建，不再触发整页 setState。
  Widget _buildCodeButton({
    required ValueListenable<int> countdown,
    required VoidCallback onSend,
  }) {
    return ValueListenableBuilder<int>(
      valueListenable: countdown,
      builder: (context, remaining, _) {
        final counting = remaining > 0;
        return SizedBox(
          height: 56,
          child: OutlinedButton(
            onPressed: counting || _isSendingCode ? null : onSend,
            style: OutlinedButton.styleFrom(
              backgroundColor: counting
                  ? _lineColor
                  : _brandGreen.withValues(alpha: 0.12),
              foregroundColor: _brandGreen,
              disabledForegroundColor: _hintColor,
              side: BorderSide.none,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              minimumSize: const Size(0, 56),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(15),
              ),
            ),
            child: Text(
              counting ? '${remaining}s' : '获取验证码',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPrimaryButton({
    required String label,
    required VoidCallback onPressed,
  }) {
    return Opacity(
      opacity: _isSubmitting ? 0.75 : 1,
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
            onPressed: _isSubmitting ? null : onPressed,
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
            child: Text(
              _isSubmitting ? '提交中...' : label,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                letterSpacing: 2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFootnote(String prefix, String action, VoidCallback onTap) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(prefix, style: const TextStyle(fontSize: 13, color: _bodyColor)),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              action,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _brandBlue,
              ),
            ),
          ),
        ),
      ],
    );
  }

  InputDecoration _fieldDecoration(
    String label, {
    String? prefixText,
    Widget? suffixIcon,
  }) {
    final borderRadius = BorderRadius.circular(15);
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: borderRadius,
      borderSide: BorderSide(color: color, width: 1.5),
    );
    return InputDecoration(
      labelText: label,
      prefixText: prefixText,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: _fieldColor,
      counterText: '',
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      border: border(_lineColor),
      enabledBorder: border(_lineColor),
      focusedBorder: border(_brandGreen),
      errorBorder: border(_dangerColor),
      focusedErrorBorder: border(_dangerColor),
      labelStyle: const TextStyle(color: _hintColor, fontSize: 15),
      floatingLabelStyle: const TextStyle(color: _brandGreen, fontSize: 12),
      errorStyle: const TextStyle(
        color: _dangerColor,
        fontSize: 11.5,
        height: 1.4,
      ),
      prefixStyle: const TextStyle(
        color: _bodyColor,
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
      suffixIconColor: _hintColor,
    );
  }
}

/// 顶部品牌区：把「键盘是否弹出」这个依赖收在这一层。
///
/// 键盘动画期间 `viewInsets` 每帧都会变，如果直接在页面 build 里读，
/// 整页（含登录/注册/画像三页）会跟着每帧重建；收在这里后只重建品牌区。
///
/// 注意：不能读 `MediaQuery.viewInsetsOf`——Scaffold 在
/// `resizeToAvoidBottomInset` 为 true（默认）时会把 body 的底部 viewInsets 抹掉，
/// 这里直接向 FlutterView 取真实的键盘高度。
class _HeroPanel extends StatefulWidget {
  const _HeroPanel({required this.builder});

  /// compact = 键盘弹出时使用紧凑版品牌区。
  final Widget Function(BuildContext context, bool compact) builder;

  @override
  State<_HeroPanel> createState() => _HeroPanelState();
}

class _HeroPanelState extends State<_HeroPanel> with WidgetsBindingObserver {
  bool _compact = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 首帧同步一次；此时还没 build，直接赋值即可。
    _compact = _readCompact();
  }

  @override
  void didChangeMetrics() {
    final compact = _readCompact();
    if (compact != _compact && mounted) {
      setState(() => _compact = compact);
    }
  }

  bool _readCompact() {
    if (!mounted) {
      return _compact;
    }
    // viewInsets 是物理像素，只需判断是否大于 0，不需要换算 dpr。
    return View.of(context).viewInsets.bottom > 0;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        alignment: Alignment.topCenter,
        child: widget.builder(context, _compact),
      ),
    );
  }
}

/// 卡片顶部的「登录 / 注册」分段控件。
///
/// 只负责展示与回调，点击后由宿主页面切换内容，0 = 登录，1 = 注册。
class _AuthSegment extends StatelessWidget {
  const _AuthSegment({required this.activeIndex, required this.onChanged});

  final int activeIndex;
  final ValueChanged<int> onChanged;

  static const _gap = 4.0;

  @override
  Widget build(BuildContext context) {
    // AnimatedDefaultTextStyle 会整体替换默认文字样式，这里先取当前样式再
    // copyWith，避免丢掉主题里的字体族（真机上会导致中文回退字体不一致）。
    final labelStyle = DefaultTextStyle.of(context).style;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _fieldColor,
        border: Border.all(color: _lineColor),
        borderRadius: BorderRadius.circular(13),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 两个页签等宽，渐变指示条用 AnimatedPositioned 在两页间平移。
          final tabWidth = (constraints.maxWidth - _gap) / 2;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutCubic,
                top: 0,
                bottom: 0,
                left: activeIndex == 0 ? 0 : tabWidth + _gap,
                width: tabWidth,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: _brandGradient,
                    borderRadius: BorderRadius.all(Radius.circular(10)),
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x6600C48C),
                        blurRadius: 16,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  _buildTab('登录', 0, labelStyle),
                  const SizedBox(width: _gap),
                  _buildTab('注册', 1, labelStyle),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTab(String label, int index, TextStyle baseStyle) {
    final active = activeIndex == index;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: active ? null : () => onChanged(index),
        child: SizedBox(
          height: 40,
          child: Center(
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              style: baseStyle.copyWith(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: active ? Colors.white : _bodyColor,
              ),
              child: Text(label),
            ),
          ),
        ),
      ),
    );
  }
}
