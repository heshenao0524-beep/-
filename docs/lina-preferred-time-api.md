# 偏好训练时间接口（给后端）

**现状**：后端没有单独修改问卷偏好时间的接口。客户端已经按本文写好，默认不调用。上线后打开开关即可，不用改代码。

## 为什么需要
用户对 AI 教练说"以后都八点练"时，要把问卷里的偏好时间（`user_questionnaire.preferred_time`）改掉。以后新生成的排期、提醒电话都跟着这个时间走。

现在只有两个问卷接口，都不合适：
- `POST /app/question`：会重新生成整份 AI 方案，可能把用户的计划换掉。
- `GET /app/question/list`：只读。

`/app/business/preferences/mine` 里也没有这个字段。

## 接口

```
PUT /app/question/preferredTime
Content-Type: application/json

{ "preferredTime": "20:00:00" }
```

- 改**当前登录用户最新一份问卷**的 `preferred_time`，格式和现在 `/app/question/list` 返回的一致（`HH:mm:ss`）。
- **只改这一个字段**，不重新生成方案，不动已有排期。已有排期客户端会自己逐条改（`PUT /app/business/schedule`）。
- 按登录用户区分，不接受 userId。
- 成功返回 `{ "code": 200, "msg": "操作成功" }`；用户没有问卷返回 4xx 并说明原因。
- 沿用 `/app/**` 的登录态和返回结构。

## 后端还要配合的
**以后生成的排期要用新的偏好时间。** 如果排期是一次性生成好未来几周的，那客户端已经把 14 天内的都挪了，更远的还是旧时间，需要后端在生成或补排时读最新的偏好时间。

## 客户端现在的行为
- 用户长期改时间时：14 天内还没练的排期，客户端逐条挪到新时刻，日期不变。今天的如果新时刻已经过了，今天那次不动。提醒电话随即重排。
- 偏好时间：接口没上线时不调用，教练会如实告诉用户"已排好的训练改好了；问卷里的偏好时间暂时改不了"。

## 联调
1. 后端上线 `PUT /app/question/preferredTime`。
2. 打开开关：`flutter build apk --dart-define=LINA_PREFERRED_TIME_API=true`，或把 `lib/api/business/preferred_time_api.dart` 里 `defaultEnabled` 改成 `true`。
3. 对 AI 教练说"以后都八点练"，确认后到"我的 → 用户偏好 → 问卷"里看偏好时间是否变成 20:00。

## 参考实现
| 内容 | 文件 |
| --- | --- |
| 接口调用 | `lib/api/business/preferred_time_api.dart` |
| 长期改时间（挪排期 + 改偏好） | `lib/call/plan_editor.dart` 的 `planLongTerm` / `apply` |
| 单次还是长期的判断 | `lib/call/time_change_intent.dart` |
