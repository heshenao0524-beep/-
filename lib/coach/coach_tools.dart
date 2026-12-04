import '../voice/live/live_bridge.dart';
import 'persona_prompts.dart';
import 'user_data_tools.dart';

/// 训练页教练可调用的工具（工程文档 §2/§3 的工具集）。
/// 名字是给模型看的，不会出现在语音里。使用约束写在工具定义本身，
/// 不在系统提示词正文里重复。
const trainingTools = <ToolDef>[
  ...coachDataTools,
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
        '倒计时中他表示先等等或还没准备好时调用，取消倒计时；他在做组时要暂停（暂停、等一下、器械有人）时调用。计数停下，进入暂停页，等他说继续。',
  ),
  ToolDef(name: 'resume', description: '暂停着，他说继续、恢复、再来时调用，回到实时指导接着做。'),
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
        '在“准备好了吗”阶段，只在听清用户肯定回答本次询问时调用。按意思判断，不限措辞。否定、疑问、沉默和背景人声都不是确认。系统进入 3-2-1 倒计时。',
  ),
  ToolDef(
    name: 'start_set',
    description:
        '组间休息时他说开始下一组、继续、来吧时调用：进入下一组的准备确认阶段；等他确认后才倒数。'
        '暂停页里他说再试，也可以调用，会接着做。',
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