import '../voice/realtime/realtime_bridge.dart';
import 'persona_prompts.dart';

/// 训练页教练可调用的工具（方案 7.1 的 M2 范围子集）。
/// 其余工具在 M4 补。名字是给模型看的，不会出现在语音里。
const trainingTools = <ToolDef>[
  ToolDef(
    name: 'start_set',
    description:
        '用户说准备好了、开始、来吧，或者在休息、复盘页说继续时必须调用：系统倒数 3、2、1 后开始下一组。不调用，这一组不会开始。'
        '做组中暂停着、或者识别被系统停了，他说继续，也可以调用，会直接接着做。',
  ),
  ToolDef(
    name: 'pause_training',
    description: '他在做组时要暂停，调用后计数真的停下。休息和复盘页没有可暂停的，不用调用。',
  ),
  ToolDef(name: 'resume_training', description: '做组中暂停着，他说继续、恢复时调用，计数接着数。'),
  ToolDef(
    name: 'end_set',
    description: '用户做不动了，或你判断应该结束这一组时调用。',
    parameters: {
      'type': 'object',
      'properties': {
        'reason': {'type': 'string', 'description': '结束原因，简短'},
      },
    },
  ),
  ToolDef(
    name: 'correct_rep_count',
    description: '用户说你数错了、告诉你实际做了几个时调用。只能改正在做的这一组；这一组结束以后改不了，会告诉你原因。',
    parameters: {
      'type': 'object',
      'properties': {
        'count': {'type': 'integer', 'description': '用户说的实际次数'},
      },
      'required': ['count'],
    },
  ),
  ToolDef(
    name: 'dispute_error',
    description: '用户说他没有犯某个错误时调用。',
    parameters: {
      'type': 'object',
      'properties': {
        'error': {'type': 'string', 'description': '错误名称，用现场情况里的说法'},
      },
      'required': ['error'],
    },
  ),
  ToolDef(
    name: 'record_weight',
    description: '用户说出本组使用的重量（公斤）时调用。',
    parameters: {
      'type': 'object',
      'properties': {
        'kg': {'type': 'number'},
      },
      'required': ['kg'],
    },
  ),
  ToolDef(
    name: 'start_review',
    description:
        '同一个问题连续出现三次左右，或这组一半以上的动作有问题时调用。'
        '让他停下来看手机上的正确动作。每组最多一次。调用前先用一句话告诉他停下、放下重量、看手机。',
  ),
  ToolDef(
    name: 'set_rest_time',
    description:
        '他要多休息一会儿（累了、说“再给我半分钟”）时，把这组之后的休息调长。只能调长，不能调短。'
        '他说多加多久，就传 extra_seconds（在现在的休息上加）；也可以传 seconds（休息总秒数）。'
        '返回里会写休息现在总共多少秒，没调成会说原因。',
    parameters: {
      'type': 'object',
      'properties': {
        'extra_seconds': {
          'type': 'integer',
          'description': '在现在的休息上再加多少秒（5 到 300）',
        },
        'seconds': {
          'type': 'integer',
          'description': '休息总秒数（10 到 600），要比现在的长才有效',
        },
      },
    },
  ),
  ToolDef(
    name: 'finish_training',
    description:
        '他说想结束今天的训练（不练了、今天到这）时调用。第一次调用一定会被拒绝，让你先问他一句要不要结束；'
        '他明确说要，再调用一次才会真的结束。',
    parameters: {
      'type': 'object',
      'properties': {
        'early': {'type': 'boolean', 'description': '是否提前结束'},
      },
    },
  ),
  ToolDef(
    name: 'save_preference',
    description:
        '他明确说出对你带练方式的要求时调用，比如“少说点”“多鼓励我”“别叫我名字”。'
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
];
