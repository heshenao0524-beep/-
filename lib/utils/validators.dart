String? Function(String?) requiredValidator(String message) {
  return (value) => value == null || value.trim().isEmpty ? message : null;
}

String? passwordValidator(String? value) {
  if (value == null || value.isEmpty) {
    return '新密码不能为空';
  }
  if (value.length < 6 || value.length > 20) {
    return '长度在 6 到 20 个字符';
  }
  return null;
}

/// 中国大陆手机号：11 位数字，第二位为 3~9。
bool isPhone(String? value) {
  if (value == null) {
    return false;
  }
  return RegExp(r'^1[3-9]\d{9}$').hasMatch(value.trim());
}

/// 短信验证码：6 位纯数字。
bool isSmsCode(String? value) {
  if (value == null) {
    return false;
  }
  return RegExp(r'^\d{6}$').hasMatch(value.trim());
}

/// 注册密码：至少 8 位，且同时含字母与数字。
bool isStrongPassword(String? value) {
  if (value == null) {
    return false;
  }
  return RegExp(r'^(?=.*[A-Za-z])(?=.*\d).{8,}$').hasMatch(value);
}

/// 密码强度打分，0 表示未填写，1 弱 ~ 4 很强。
///
/// 计分口径：长度达标 +1、同时含大小写 +1、含数字 +1、含符号 +1。
int passwordScore(String value) {
  if (value.isEmpty) {
    return 0;
  }
  var score = 0;
  if (value.length >= 8) score++;
  if (RegExp('[a-z]').hasMatch(value) && RegExp('[A-Z]').hasMatch(value)) {
    score++;
  }
  if (RegExp(r'\d').hasMatch(value)) score++;
  if (RegExp(r'[^A-Za-z0-9]').hasMatch(value)) score++;
  return score;
}
