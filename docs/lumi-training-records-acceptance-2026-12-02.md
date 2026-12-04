# Lumi 训练记录交付验收 · 2026-12-02

**范围：从首页计划或单动作进入 AI 指导后，记录实绩、上报同一场和按场查询。判定：客户端和隔离验证通过，真实业务服务与真人新聊天的发布门槛仍未通过。** 本轮没有调整欢迎词、准备确认、倒计时、模型和话轮节奏，也没有推送仓库。

## 有哪些证据

| 环节 | 检查 | 结论与边界 |
| --- | --- | --- |
| 原始失败 | 三星真机留存日志：19:59:33.694，`POST /api/v1/session/start` 请求失败，耗时 37 ms；本机显示的文案与客户端 HTTP 404 映射一致。同配置地址，不带认证只读 `recover` / `reports`，均为 HTTP 200、业务码 401 | 可以定位到训练业务请求，**不能**凭该日志断言真实 HTTP 状态或接口一定没有部署。未提取手机令牌、未在未知账号创建训练 |
| 全目录计次 | 参数化测试读取 App 内置动作索引：蝴蝶机夹胸、坐姿推胸、平板推胸、上斜推胸、哑铃侧平举、坐姿肩推、反向飞鸟；另加一个未识别编码仅计数样本 | 7 个目录动作均走公共记录与回读；额外样本不算第 8 个已上线动作。算法事件为测试输入，**不验证识别准确率** |
| 流程与纠错 | 多动作、多组；同一动作在计划中出现两次；暂停后提前结束；重做、跳过；只看演示退出；一次多条纠错、组后用户提出异议；同日两场次数不同 | 以动作实例、组号、尝试号区分。结束页与本机报告读取相同的已提交组；只看演示没有完成成绩。逐组保留真实次数、观察到的错误、已评估次数和异议；不以没收到提示判断动作完美 |
| 传输故障 | 使用独立状态的进程内测试服务，模拟 start / event / end 各自已提交却丢回包，重新创建持久层与发送器；错账号、错回执、报告不匹配以及本机写盘失败 | 这些用例中重传没有重复场次/次数；不支持安全重放时保留数据，不盲补；回执序号或终态报告不匹配不标已同步。写盘失败有可见状态与重试。不是对线上服务幂等性的证明 |
| 跨会话查询 | 使用新建的 `CoachDataTools` 走真正的 `query_user_data(reports)` 处理器，分别使用重开的设备文件和空设备目录+测试服务；核对同场 ID、逐组次数、异议和来源 | 客户端工具可查，本机待同步、已核过云端的本机副本、云端来源有区别。**不等于线上模型已经选对工具并说对** |
| 真机落盘 | 三星 SM-S9360，隔离应用 `qa.lumi.offline.record_probe`，真实 Android 私有目录；调用产品的 `SessionFlow`、`SessionSync` 和 `TrainingJournal`，业务传输故意离线。第一次启动写入 1 组实际输入 3/4 次、有 1 个测试纠错并提出异议；`am force-stop` 后第二个进程读取 | 两个不同进程分别得到 `seed 1`、`recovered pending 1-set 3-reps dispute account-isolated`。提前结束、逐组数据及待同步均保留，其他测试账号不可见。数据来自探针，**不是真人运动**。测试后移除隔离应用，未向产品账号写测试成绩 |
| 真机安装 | 保留数据覆盖安装 `com.example.flutter_lina`，从手机 `pm path` 读实际 `base.apk` 并核对 SHA-256，启动 MainActivity | 原装包 `deb91df5…`；本次最终包 `0dde97f0a153040f4d84714ad1190ecaded7719549579cc3db4393ea2d1886cc` 与手机一致。启动返回 `Status: ok`。安装成功不能替代业务闭环 |

最终验证：`flutter test --no-pub --reporter expanded` **1,634 项通过，0 失败**（4 分 29 秒）；`flutter analyze --no-pub` **无问题**。`flutter build apk --release --no-pub` 成功；构建保留了现有部分插件未来需迁移 Kotlin Gradle 插件的警告，不影响本次安装。

自动化入口：`test/coach/training_record_chain_test.dart`、`test/coach/session_sync_test.dart`、`test/coach/local_report_store_test.dart`、`test/coach/user_data_tools_test.dart`、`test/mine/training_records_page_test.dart`、`test/session/`。真机探针源码：`tool/diagnostics/training_record_device_probe.dart`（须在独立包名下运行，不要覆盖产品包或写入用户账号）。

## 后端接入与验收契约（客户端已实现，服务端能力待确认）

- 认证身份来自业务会话，不接受模型或客户端指定任意用户 ID。`start` 入参含 `record_protocol:1`、本地生成的 `client_session_id`、`started_at`、原计划与动作列表；同账号、同客户端场次必须映射到同一 `session_id`。回传 `session_id`、`client_session_id`、`record_protocol:1`。若首次请求结果不明，客户端在重放前读取 `GET /api/v1/session/capabilities`（`data.record_protocol:1` 表示支持本协议）；不能确认时保留待核对，不无限重建训练。
- `POST /session/event` 使用对应的真实服务端会话 ID、`event_id`、从 1 递增的 `seq`、动作实例下标、组号、尝试号；原始事件含时间与动作编码。服务端按账号+会话+事件 ID 去重；业务成功还须返回匹配的 `session_id`、`event_id`、`seq`。只有 `set_committed` 形成组实绩，重做/跳过及单次纠错不是新的一组。快照是辅助进度，不能覆盖终态或代替组事实。
- `POST /session/end` 须等待所有事件已确认，传 `last_seq`、`end_reason`、客户端结束时间。服务端对无缺口的本场冻结结果，返回相同的双 ID、`last_seq`、`status:completed`、唯一 `report_id`；缺号或内容冲突不得虚报完成。客户端保留事件明细和已确认游标。**若服务端在已确认后又丢失事件，现版不会猜测缺口并自动修复服务器历史。**
- 独立 `GET /api/v1/reports/{report_id}` 须返回双 ID、报告 ID、原 `started_at`、`status`、`end_reason`、`last_seq`、`total_sets`、`total_reps`、有序 `set_facts`。逐组至少能回读发送的 `set_committed` 事实（含 `event_id/seq/at`、动作下标/编码/名称、组与尝试、覆盖类型、目标与实绩、已评估次数、纠错及异议、提前结束/暂停标记）；异议包括组后对该尝试的修正。客户端核对后才标已同步。只返回空对象、普通 HTTP 200、汇总组次数都不够。旧报告可继续查看，不反向伪造逐组资料。

## 尚未通过，以及怎样签收

1. **测试业务后端与真人闭环。** 此工作区及检查到的邻近仓库为客户端，没有可修改的业务后端，也未确认有可写的授权测试账号。需要服务端同事核对 `start` 的路由/鉴权/返回字段、确认上述协议与应用配置的环境一致。在手机登录测试账号（一律不要在聊天粘贴长期密钥）。首页做一次跨动作、多组计划；从单动作入口再做不同次数的一场。至少一场有实际算法提示，记下提示对应哪次，以及用户是否提出异议。没有触发就记未观测，不补造错误。
2. **不用本机缓存核对、再让模型回答。** 用独立业务测试会话读取该 `report_id`；可用 `tool/diagnostics/verify_training_report.py`，以测试 API 前缀和独立记录的期望 JSON 作参数，短时业务 token 通过环境变量 `LUMI_TEST_BUSINESS_TOKEN` 注入。脚本只做指定报告的 GET，不读 App 文件；校验双 ID、终态、总量、逐组次数、纠错与异议。`--help` 有用法，匹配函数已用正例及错账号场次/终态/组数/异议反例检查，尚无真实测试环境回读结果。随后新开 Lumi 聊天，问“刚才第二组做了几次、你提醒过我什么、哪一条我说不认同？”记录**实际执行的工具、场次、来源和口头回答**，和独立证据逐项比对。再问上一场，不能两场相加。文字、主动电话、提醒电话及实时带教的真人语音表现不由此文签收。
3. **剩余边界。** 目前只可从保存有原始计划/动作模型的新版本本机场次续练；旧版快照、换机后的半场不能拿“今天的计划”冒充原场。计时实时指导、手动记录入口未在本轮开放。业务记录能独立读取；长期记忆摘要按场次去重、受开关约束，但异常中断后所有派生摘要自动重建、全量历史对账未作验收。没有无条件的零丢失保证：手机磁盘不可写或在本机提交完成前被杀，要以最后成功落盘的事实为准。

### 独立回读脚本的输入

以下只说明文件形状，**不是测试成绩**。现场由测试员填真实标识与观察值，保存到仓库外。不要从手机的本地报告复制整个文件当作期望值，尤其要独立记下实际次数/异议。

```json
{"client_session_id":"CLIENT_ID","session_id":"SERVER_SESSION_ID","report_id":"REPORT_ID","end_reason":"ended_early","total_sets":1,"total_reps":3,"set_facts":[{"action_index":0,"action_code":"ACTION_CODE","set":1,"attempt":1,"reps":3,"errors":{"实际提示名称":[2]},"disputed":["实际提示名称"]}]}
```

```sh
# 使用已授权的测试业务账号，在本机环境注入短期 token；不要放入仓库、聊天或命令行参数。
python3 tool/diagnostics/verify_training_report.py "$LUMI_TEST_API_BASE" /path/outside/repository/observed.json
```
