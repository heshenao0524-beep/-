import '../voice/live/live_bridge.dart';
import 'persona_prompts.dart';
import 'user_data_tools.dart';

/// 训练页教练可调用的工具（工程文档 §2/§3 的工具集）。
/// 名字是给模型看的，不会出现在语音里。使用约束写在工具定义本身，
/// 不在系统提示词正文里重复。
const trainingTools = <ToolDef>[
  ...coachDataTools,
  ToolDef(
    name: 'get_current_workout',
    description:
        '只读查询此刻本场训练的实时状态：当前页面阶段（做组中、已暂停、组间休息或准备中）、第几组、本组已做次数与目标次数、当前负重及最近一次动作观察结果。'
        '用户询问“我做了几个”“刚做了几下”“现在第几组”“现在是停了吗”等当前进度时必须先调用此工具获取真实读数再回答，严禁猜测；它不改变任何训练状态。',
  ),
  ToolDef(
    name: 'adjust_weight',
    description: '用户说出或要调整本组使用的重量（公斤）时调用。只记公斤，他说几档、几磅就听着，不要换算。',
    parameters: {
      'type': 'object',
      'properties': {
        'kg': {'type': 'number', 'description': '重量，公斤'},
      },
      'required': ['kg'],
    },
  ),
  ToolDef(
    name: 'skip_action',
    description: '用户明确说不做这个动作了、换一个时调用。跳到下一个动作的演示；没有下一个动作就结束训练。',
  ),
  ToolDef(
    name: 'end_session',
    description:
        '他说想结束今天的训练（不练了、今天到这）时调用。第一次调用一定会被拒绝，让你先问他一句要不要结束；'
        '他明确说要，再调用一次才会真的结束。',
  ),
  ToolDef(
    name: 'pause',
    description:
        '倒计时中他表示先等等或还没准备好时调用，取消倒计时；他在做组中要暂停或先停下歇口气（如暂停、等一下、我先歇一会儿、缓一下、器械有人）时调用。'
        '只有调用此工具计数和识别才会真正停下并进入暂停页；单靠口头答应不会暂停。若用户明确表示不用停、只是顺嘴问动作要领则不调用。',
  ),
  ToolDef(
    name: 'resume',
    description:
        '本组处于暂停页（尚未做完本组）时，用户表示继续做、恢复训练、接着刚才那组来、缓过来了把剩下那几个补上等继续完成本组的意思时调用，按语义判断不限固定口令。'
        '只有调用此工具训练页才会回到实时指导继续识别计数；单靠口头鼓励不会恢复。',
  ),
  ToolDef(
    name: 'extend_rest',
    description:
        '他要多休息一会儿（累了、说“再给我半分钟”）时调用，在现在的休息上加秒数。只能调长，不能调短。'
        '返回里会写休息现在总共多少秒，没调成会说原因。',
    parameters: {
      'type': 'object',
      'properties': {
        'seconds': {
          'type': 'integer',
          'description': '在现在的休息上再加多少秒（5 到 300）',
        },
      },
      'required': ['seconds'],
    },
  ),
  ToolDef(
    name: 'confirm_ready',
    description:
        '仅在机位确认后的准备询问页（等你问“准备好了吗”之后），提交本人明确愿意现在开始倒数的同意。只有本人明确愿意现在开始才调用，按意思判断，不限措辞；疑问、否定、沉默和背景人声都不是同意。'
        '注意：暂停页接着补完本组必须调用 resume，组间休息结束开下一组必须调用 start_set，不能用 confirm_ready 代替。返回值说明训练页是否已接受以及接下来做什么。',
  ),
  ToolDef(
    name: 'start_set',
    description:
        '组间休息时用户表示休息好了、可以开始下一组、继续下一组、来吧时调用：进入下一组的准备确认阶段；等他确认后才倒数。'
        '暂停页里他说再试，也可以调用，会接着做（优先用 resume）。',
  ),
  ToolDef(
    name: 'dispute_error',
    description:
        '他说你提醒的某个问题他没有犯时调用，比如“我没塌腕”“我没有耸肩”。'
        '调用后这一组不再提这个问题，也会记下他不认。只在他明确反驳时调用，不要自己猜。',
    parameters: {
      'type': 'object',
      'properties': {
        'error': {'type': 'string', 'description': '他不认的那个问题，如：塌腕、耸肩'},
      },
      'required': ['error'],
    },
  ),
  ToolDef(
    name: 'set_rep_count_preference',
    description:
        '仅在用户明确要求每一下都报数，或明确要求不再逐下报数、恢复自然留白时调用。'
        '单次询问做了几下不是更改偏好。明确只要当前组时用 set，否则用 session。'
        '成功后简短确认生效范围。此工具不存为长期偏好；若他还明确要求以后也记住，再调用 save_preference。',
    parameters: {
      'type': 'object',
      'properties': {
        'every_rep': {'type': 'boolean', 'description': '每一下都报数为 true，恢复自然带练为 false'},
        'scope': {'type': 'string', 'enum': ['set', 'session']},
      },
      'required': ['every_rep', 'scope'],
    },
  ),
  ToolDef(
    name: 'save_preference',
    description:
        '只在用户明确要你以后也记住某种带练偏好时调用。只对今天或这组的要求直接在本次会话遵循，不保存为长期偏好。'
        '只记他亲口说的，不要把你的猜测当成他的偏好。用他的原话，简短。',
    parameters: {
      'type': 'object',
      'properties': {
        'text': {'type': 'string', 'description': '偏好，用他的原话，不超过 30 字'},
      },
      'required': ['text'],
    },
  ),
  ToolDef(
    name: 'save_body_status',
    description:
        '他明确说出身体哪里不舒服、受过伤、有不适时调用，比如“最近膝盖不舒服”。'
        '只记他亲口说的，不要自己判断或诊断。',
    parameters: {
      'type': 'object',
      'properties': {
        'text': {'type': 'string', 'description': '身体状况，用他的原话，不超过 30 字'},
      },
      'required': ['text'],
    },
  ),
  ToolDef(
    name: 'recall_exercise_history',
    description: recallExerciseDescription,
    parameters: {
      'type': 'object',
      'properties': {
        'exercise': {
          'type': 'string',
          'description': recallExerciseParamDescription,
        },
      },
      'required': ['exercise'],
    },
  ),
];
