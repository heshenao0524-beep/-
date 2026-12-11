import '../coach/persona_prompts.dart';
import 'coach_reminder.dart';
import '../coach/user_data_tools.dart';
import '../voice/live/live_bridge.dart';

/// 通话里教练能用的工具。
///
/// 只放**真的能做到**的：看计划、推迟训练、记偏好和身体状况、挂断。
/// 换动作、改组数、设休息日这些后端没有接口，不放进来；用户提到时教练应当
/// 如实说“这个我现在改不了，你可以在计划页改”（提示词里写了）。
const callTools = <ToolDef>[
  ...coachDataTools,
  scheduleReminderTool,
  ToolDef(
    name: 'get_plan',
    description: '查看他今天起一周内的训练安排（日期、时间、是否已完成）。他问计划或要改时间前先看。',
  ),
  ToolDef(
    name: 'postpone_training',
    description:
        '只改某一天的这一次训练。**必须先问清是只改这一次，还是以后都改；他说只改这次、'
        '并明确同意后才调用。** 长期改用 change_preferred_time。改动在挂断后才会真正生效。',
    parameters: {
      'type': 'object',
      'properties': {
        'new_time': {
          'type': 'string',
          'description': '新的时间，格式 yyyy-MM-dd HH:mm，本地时间',
        },
        'date': {
          'type': 'string',
          'description': '要改哪一天的训练，格式 yyyy-MM-dd。不填就是今天',
        },
      },
      'required': ['new_time'],
    },
  ),
  ToolDef(
    name: 'change_preferred_time',
    description:
        '长期改他的训练时间：以后每天都在这个时间练，提醒电话也跟着改，之后已排好的训练一起挪过去。'
        '**只在他确认是长期改（不是只改这一次）后调用。** 改动在挂断后才会真正生效。',
    parameters: {
      'type': 'object',
      'properties': {
        'time': {'type': 'string', 'description': '每天的训练时间，格式 HH:mm'},
      },
      'required': ['time'],
    },
  ),
  ToolDef(
    name: 'save_preference',
    description: '他明确说出对你的要求时调用，用他的原话，不超过 30 字。只记他亲口说的。',
    parameters: {
      'type': 'object',
      'properties': {
        'text': {'type': 'string'},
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
    description: '他明确说出身体哪里不舒服或受过伤时调用，用他的原话，不超过 30 字。不要自己判断或诊断。',
    parameters: {
      'type': 'object',
      'properties': {
        'text': {'type': 'string'},
      },
      'required': ['text'],
    },
  ),
  ToolDef(
    name: 'note_today_state',
    description: noteTodayStateDescription,
    parameters: noteTodayStateParameters,
  ),
  ToolDef(
    name: 'record_period_status',
    description: recordPeriodDescription,
    parameters: recordPeriodParameters,
  ),
  ToolDef(
    name: 'end_call',
    description:
        '挂断电话。当他说没别的事了、先这样、再见、拜拜，或者你正在说道别语时，'
        '必须在说道别的同一轮立即调用此工具，不调用电话不会挂断。',
  ),
];
