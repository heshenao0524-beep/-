import 'package:flutter/material.dart';

import '../../api/business/schedule_api.dart';
import '../../app/modal.dart';
import '../../models/exercise.dart';
import '../../utils/ui.dart';

/// 动作库「加入今日动作」底部面板。
///
/// 返回 true 表示保存成功，调用方负责回首页并刷新。
Future<bool> showAddTodayActionSheet(
  BuildContext context, {
  required Exercise exercise,
  ScheduleApi? api,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _AddTodayActionSheet(
      exercise: exercise,
      api: api ?? ScheduleApi.instance,
    ),
  );
  return result == true;
}

class _AddTodayActionSheet extends StatefulWidget {
  const _AddTodayActionSheet({required this.exercise, required this.api});

  final Exercise exercise;
  final ScheduleApi api;

  @override
  State<_AddTodayActionSheet> createState() => _AddTodayActionSheetState();
}

class _AddTodayActionSheetState extends State<_AddTodayActionSheet> {
  int _sets = 3;
  int _reps = 12;
  bool _saving = false;
  late TimeOfDay _startTime = _defaultStartTime();

  static TimeOfDay _defaultStartTime() {
    final now = DateTime.now().add(const Duration(minutes: 10));
    var minute = ((now.minute + 4) ~/ 5) * 5;
    var hour = now.hour;
    if (minute >= 60) {
      minute = 0;
      hour = (hour + 1) % 24;
    }
    return TimeOfDay(hour: hour, minute: minute);
  }

  String get _timeLabel {
    final hour = _startTime.hour.toString().padLeft(2, '0');
    final minute = _startTime.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _startTime,
      helpText: '选择今日开始时间',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (picked != null && mounted) {
      setState(() => _startTime = picked);
    }
  }

  Future<void> _submit() async {
    final exerciseId = widget.exercise.id;
    if (exerciseId == null) {
      await Modal.of(context).alertError('动作缺少 ID，无法加入', title: '加入失败');
      return;
    }
    setState(() => _saving = true);
    final now = DateTime.now();
    final scheduled = DateTime(
      now.year,
      now.month,
      now.day,
      _startTime.hour,
      _startTime.minute,
    );
    try {
      await widget.api.addQuickAction(
        exerciseId: exerciseId,
        targetSets: _sets,
        targetType: 'reps',
        targetReps: _reps,
        scheduledDate: scheduled,
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error, stackTrace) {
      logUiError('加入今日动作失败', error, stackTrace);
      if (mounted) {
        await Modal.of(context).alertError(error.toString(), title: '加入失败');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: _line,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '加入今日动作',
                          style: TextStyle(
                            color: _ink,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          widget.exercise.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _hint, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.close_rounded, size: 20),
                    color: _hint,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _StepperRow(
                label: '组数',
                value: '$_sets 组',
                onMinus: _sets > 1 ? () => setState(() => _sets--) : null,
                onPlus: _sets < 10 ? () => setState(() => _sets++) : null,
              ),
              const SizedBox(height: 12),
              _StepperRow(
                label: '每组次数',
                value: '$_reps 次',
                onMinus: _reps > 1 ? () => setState(() => _reps--) : null,
                onPlus: _reps < 100 ? () => setState(() => _reps++) : null,
              ),
              const SizedBox(height: 12),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: _saving ? null : _pickTime,
                  borderRadius: BorderRadius.circular(15),
                  child: Container(
                    height: 54,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      color: _field,
                      borderRadius: BorderRadius.circular(15),
                      border: Border.all(color: _line),
                    ),
                    child: Row(
                      children: [
                        const Text(
                          '今日开始时间',
                          style: TextStyle(
                            color: _ink,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _timeLabel,
                          style: const TextStyle(
                            color: _brandInk,
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(
                          Icons.schedule_rounded,
                          size: 18,
                          color: _hint,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                height: 52,
                child: FilledButton(
                  onPressed: _saving ? null : _submit,
                  style: FilledButton.styleFrom(
                    backgroundColor: _brand,
                    disabledBackgroundColor: _line,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          '确认加入',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StepperRow extends StatelessWidget {
  const _StepperRow({
    required this.label,
    required this.value,
    required this.onMinus,
    required this.onPlus,
  });

  final String label;
  final String value;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _field,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: _line),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              color: _ink,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          _StepButton(icon: Icons.remove_rounded, onTap: onMinus),
          SizedBox(
            width: 62,
            child: Text(
              value,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          _StepButton(icon: Icons.add_rounded, onTap: onPlus),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: enabled ? Colors.white : _line.withAlpha(120),
          shape: BoxShape.circle,
          border: Border.all(color: _line),
        ),
        child: Icon(icon, size: 17, color: enabled ? _brandInk : _hint),
      ),
    );
  }
}

const _ink = Color(0xFF0E1726);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
