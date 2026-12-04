import '../memory/memory_models.dart';
import '../memory/profile_loader.dart';
import 'period_record_store.dart';

/// AI 教练对话页首屏动态问候与快捷问题。
class HeroCareCopy {
  const HeroCareCopy({
    required this.title,
    required this.subtitle,
    required this.suggestions,
  });

  final String title;
  final String subtitle;
  final List<String> suggestions;

  static const defaults = HeroCareCopy(
    title: '练之前，先聊聊你的状态。',
    subtitle: '计划、动作，或今天的小小疲惫，都可以告诉我。',
    suggestions: ['今天有点累，训练怎么调整？', '换一个在家能练的动作', '帮我看看今天的计划'],
  );
}

/// 基于真实档案、训练历史、身体近况与生理期记录生成主动关怀线索与首屏问候。
///
/// 不编造不存在的状态：没有匹配数据时一律返回空列表或默认文案。
class CareCueBuilder {
  const CareCueBuilder._();

  static DateTime _midnight(DateTime d) {
    final local = d.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  /// 计算距离最近一次真实训练相隔的自然日数；无训练记录时返回 `null`。
  static int? daysSinceLastWorkout(UserMemory? raw, {required DateTime now}) {
    if (raw == null || !raw.enabled) return null;
    DateTime? latest;
    for (final h in raw.history) {
      if (latest == null || h.date.isAfter(latest)) latest = h.date;
    }
    for (final s in raw.summaries) {
      if (s.source != MemorySource.training) continue;
      if (latest == null || s.at.isAfter(latest)) latest = s.at;
    }
    if (latest == null) return null;
    final diff = _midnight(now).difference(_midnight(latest)).inDays;
    return diff < 0 ? 0 : diff;
  }

  /// 生成供对话页与电话提示词使用的场下主动关怀线索（不含内部术语）。
  static List<String> buildCareCues({
    UserMemory? rawMemory,
    UserProfile? profile,
    PeriodStatusSummary? periodStatus,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final cues = <String>[];
    final allowPeriod =
        profile?.gender != '男' && profile?.periodTrackingEnabled != false;

    if (allowPeriod && periodStatus != null) {
      cues.add(
        periodStatus.isActive
            ? '生理期关怀：${periodStatus.promptSummary}。先体贴接住感受，主动支持减量或改天再练'
            : '生理期恢复关怀：${periodStatus.promptSummary}',
      );
    }

    if (rawMemory != null && rawMemory.enabled) {
      final gapDays = daysSinceLastWorkout(rawMemory, now: current);
      if (gapDays != null && gapDays >= 4 && gapDays <= 90) {
        cues.add(
          '断练回归零负罪感：距上次训练已隔$gapDays天，像老朋友重逢一样自然打招呼，'
          '严禁追问为什么没练或制造打卡焦虑，告诉他今天回来动一动找找感觉就很棒',
        );
      }

      if (rawMemory.bodyStatus.isNotEmpty) {
        final latestBody = rawMemory.bodyStatus.last;
        final bodyDays = _midnight(
          current,
        ).difference(_midnight(latestBody.at)).inDays;
        if (bodyDays >= 1 && bodyDays <= 5) {
          cues.add(
            '旧伤与不适回访：他$bodyDays天前提到过「${latestBody.text}」，'
            '如果话题合适可以顺口轻声问一句现在好点没有，一次只问这一个轻问题，他不想多聊就打住',
          );
        }
      }

      if (rawMemory.history.isNotEmpty && rawMemory.history.last.stoppedEarly) {
        final earlyDays = _midnight(
          current,
        ).difference(_midnight(rawMemory.history.last.date)).inDays;
        if (earlyDays >= 0 && earlyDays <= 3) {
          cues.add('上次提前结束体谅：最近那场训练他中途停下了，别提没练完的事，温和接住他今天的节奏');
        }
      }
    }

    return cues;
  }

  /// 生成 AI 教练对话页首屏动态问候与建议按钮。
  static HeroCareCopy buildHeroGreeting({
    UserMemory? rawMemory,
    UserProfile? profile,
    PeriodStatusSummary? periodStatus,
    bool hasUndoneTodayPlan = false,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final allowPeriod =
        profile?.gender != '男' && profile?.periodTrackingEnabled != false;

    if (allowPeriod && periodStatus != null) {
      if (periodStatus.isActive) {
        return const HeroCareCopy(
          title: '这两天身体特殊时期，慢慢来就好。',
          subtitle: '想调慢节奏、改天再练，或者聊聊状态，我都在。',
          suggestions: [
            '今天身体有点沉，帮我把训练往后挪一下',
            '生理期这几天适合做点什么轻活动？',
            '大姨妈结束了，帮我记一下',
          ],
        );
      }
      return const HeroCareCopy(
        title: '身体刚恢复轻快，今天找找感觉？',
        subtitle: '不用急着上强度，按你舒服的节奏慢慢来。',
        suggestions: [
          '帮我看看今天的计划',
          '刚恢复训练，今天需要注意什么？',
          '今天有点累，训练怎么调整？',
        ],
      );
    }

    if (rawMemory != null && rawMemory.enabled) {
      if (rawMemory.bodyStatus.isNotEmpty) {
        final latestBody = rawMemory.bodyStatus.last;
        final bodyDays = _midnight(
          current,
        ).difference(_midnight(latestBody.at)).inDays;
        if (bodyDays >= 1 && bodyDays <= 5) {
          return HeroCareCopy(
            title: '前两天说不舒服的地方，好点了吗？',
            subtitle: '先跟我说说今天身体的感觉，我们再看怎么练。',
            suggestions: [
              '好多了，帮我看看今天的计划',
              '还是有点不舒服，今天怎么调整？',
              profile?.gender == '女' ? '今天来大姨妈了，帮我记一下' : '换一个在家能练的动作',
            ],
          );
        }
      }

      final gapDays = daysSinceLastWorkout(rawMemory, now: current);
      if (gapDays != null && gapDays >= 4 && gapDays <= 90) {
        return const HeroCareCopy(
          title: '好几天没见啦，回来动一动就很棒。',
          subtitle: '不用补课也不用有压力，随时聊聊你今天的状态。',
          suggestions: [
            '好几天没练了，今天怎么轻松找回状态？',
            '帮我看看今天的计划',
            '今天有点累，训练怎么调整？',
          ],
        );
      }
      if (gapDays == 1) {
        return const HeroCareCopy(
          title: '昨天练完，今天身上酸不酸？',
          subtitle: '跟我说说恢复得怎么样，或者看看今天的安排。',
          suggestions: [
            '昨天练的地方有点酸，今天还能练吗？',
            '帮我看看今天的计划',
            '今天有点累，训练怎么调整？',
          ],
        );
      }
    }

    if (hasUndoneTodayPlan && (current.hour >= 22 || current.hour < 5)) {
      return const HeroCareCopy(
        title: '这么晚还没睡呀，今天辛苦啦。',
        subtitle: '没顾上练也没关系，想改明天的安排随时跟我说。',
        suggestions: [
          '今天太晚了，帮我改一下训练时间',
          '睡前有什么放松肩膀的小动作？',
          '今天有点累，训练怎么调整？',
        ],
      );
    }

    return HeroCareCopy.defaults;
  }
}
