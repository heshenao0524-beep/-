# Flutter_LiNa

## 版本信息

- 当前版本：`1.0.1`

## 版本更新记录

### v1.0.1
- 封装通用上传组件file_upload。

- 新增统一日志能力，记录网络、会话和页面异步异常；日志会脱敏密码、验证码、令牌等敏感字段。
<img src="static/5.png">

## 快速开始

```sh

```

## 功能特性

- 登录页：内置账号、密码、验证码输入，以及用户协议、隐私协议入口。

- 会话管理：通过 `AppSession` 维护 token、用户资料、角色和权限信息。
- 权限展示：`Auth`、`HasRole`、`HasPermi` 分别对齐lina-vue 的 `$auth`、`v-hasRole`、`v-hasPermi`。
- 缓存：`Cache.session`、`Cache.local` 分别对齐lina-vue 的 `$cache.session`、`$cache.local`。
- 弹窗：`Modal.of(context)` 对齐lina-vue 的 `$modal`，提供消息、确认、输入与加载遮罩。
- 主体框架：首页、工作台、我的三栏底部导航，使用 `IndexedStack` 保持页面状态。
- 工作台：包含轮播横幅和系统管理九宫格入口。
- 个人中心：包含资料、头像、密码、帮助、设置、关于等页面骨架。
- 日志与排错：网络请求、会话操作和页面异步异常统一记录日志，请求与响应中的密码、验证码、令牌等敏感字段会自动脱敏。

## 演示图
<table>
    <tr>
      <td><img src="static/1.png"/></td>
      <td><img src="static/2.png"/></td>
      <td><img src="static/3.png"/></td>
      <td><img src="static/4.png"/></td>
    </tr>
</table>

## 技术栈

- Flutter / Dart SDK `^3.12.2`
- Material 3
- `dart:io` HttpClient 网络请求封装
- `logger` 结构化日志输出
- `flutter_lints` 代码规范
- `shared_preferences` 缓存

## 目录结构

```text

```

## 环境要求

请先安装 Flutter SDK，并确保本机环境检查通过：

```sh
flutter doctor
```

项目当前 Dart SDK 约束为 `^3.12.2`，请使用兼容版本的 Flutter。

训练页默认使用内置 640 姿态模型，安装包同时保留 320 模型。未接入正式路由的离线语音示例 `PoseVoicePage` 只在单独的开发构建中使用：在该构建的 `pubspec.yaml` 中加入 `assets/models/kws/`、`assets/models/asr/stream/`、`assets/models/asr/offline/`，并将示例接入开发入口。正式包不包含这些语音权重。

## 快速开始

安装依赖：

```sh
flutter pub get
```

运行应用：

```sh
flutter run
```



```text

```

常用默认登录账号可使用：

```text
账号：admin
密码：admin123
```

## 常用命令

格式化代码：

```sh
dart format .
```

静态分析：

```sh
flutter analyze
```

构建 Android 安装包：

```sh
flutter build apk
```

构建 iOS 应用：

```sh
flutter build ios
```

## 接口说明

网络基础配置位于 `lib/network/lina_api_client.dart`。默认请求会把登录后获得的 token 写入 `Authorization` 请求头，接口返回业务码非 `200` 时会转换为本地异常消息。

当前登录相关接口位于 `lib/api/login_api.dart`：

- `POST /app/login`：账号密码登录并获取 token（App 端不使用图形验证码）。
- `POST /app/smsCode`：发送短信验证码（`scene` 为 login / register / forgot）。
- `POST /app/smsLogin`：短信验证码登录，手机号未注册时自动注册。
- `POST /app/register`：手机号 + 短信验证码注册账号。
- `POST /app/forgotPassword`：短信验证码重置密码。
- `GET /getInfo`：获取用户信息、角色和权限。
- `POST /logout`：退出登录。

## 开发约定

- 新增业务接口时优先放入 `lib/api/`，复用 `LiNaApiClient`。
- 与登录态、用户资料、权限相关的状态优先通过 `AppSession` 管理。
- 页面级 UI 放在 `lib/pages/`，跨页面复用组件放在 `lib/widgets/`。

## 权限控制

登录成功后，`AppSession` 会从 `/getInfo` 保存 `roles` 与 `permissions`。`Auth.of(context)`
是lina-vue `$auth` 的 Flutter 等价物。

| lina-vue `$auth` | Flutter |
| --- | --- |
| `hasPermi` / `hasPermiOr` / `hasPermiAnd` | `Auth.of(context).hasPermi(...)` / `hasPermiOr(...)` / `hasPermiAnd(...)` |
| `hasRole` / `hasRoleOr` / `hasRoleAnd` | `Auth.of(context).hasRole(...)` / `hasRoleOr(...)` / `hasRoleAnd(...)` |

使用 `HasPermi`、`HasRole` 控制 UI 展示时，传入的多个标识任一匹配即可渲染子组件：

```dart
HasPermi(
  permissions: const ['system:user:add'],
  child: FilledButton(
    onPressed: createUser,
    child: const Text('新增用户'),
  ),
);

HasRole(
  roles: const ['admin', 'common'],
  child: const Text('管理员或普通用户可见'),
);
```

`admin` 角色拥有全部角色权限，`*:*:*` 拥有全部操作权限。工作台的每个系统入口均通过
`HasPermi` 独立控制展示；`AppSession` 资料刷新后，依赖它的权限组件会自动刷新。此功能仅控制
UI 展示，接口仍必须由服务端执行权限校验。

## 缓存

`Cache` 是 lina-vue `$cache` 的 Flutter 等价物。应用启动时已完成初始化；其 API 为异步调用：

```dart
await Cache.session.set('redirect', '/work');
final redirect = await Cache.session.get('redirect');

await Cache.local.setJSON('settings', {'theme': 'dark'});
final settings = await Cache.local.getJSON('settings');
await Cache.local.remove('settings');
```

`session` 在应用进程结束后清除，`local` 使用设备存储并在应用重启后保留。两者均提供
`keys`、`set`、`get`、`setJSON`、`getJSON`、`remove`。“我的 - 缓存列表”可管理这两类
缓存的键值数据。

### `Cache.session` 与 `AppSession` 的区别

| 对象 | 用途 | 生命周期 | 是否触发 UI 刷新 |
| --- | --- | --- | --- |
| `AppSession` | 当前登录态：token、用户信息、角色、权限 | 退出登录时主动清理 | 是，继承 `ChangeNotifier` |
| `Cache.session` | 任意临时键值数据，如页面跳转地址、未提交筛选条件 | 应用进程结束后清理 | 否，仅存取数据 |

登录信息应继续由 `AppSession` 管理；`Cache.session` 仅用于不需要响应式更新的通用临时数据。

## 弹窗

`Modal.of(context)` 是 lina-vue `$modal` 的 Flutter 等价物，包含 `msg`、`msgError`、
`msgSuccess`、`msgWarning`、`alert`、`confirm`、`prompt`、`loading` 与
`closeLoading` 等方法：

```dart
final modal = Modal.of(context);
if (await modal.confirm('确定删除该记录吗？')) {
  modal.msgSuccess('删除成功');
}
```
# -
