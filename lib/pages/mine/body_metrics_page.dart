import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/body_metrics_api.dart';
import '../../models/body_metrics.dart';
import '../../utils/ui.dart';

/// 身体数据：当前体重/体脂率、变化趋势、历史记录，并支持记录今日数据。
///
/// 读写都使用 `/app/business/bodyMetrics/mine`（当前登录用户，后台按日期 upsert）。
class BodyMetricsPage extends StatefulWidget {
  const BodyMetricsPage({super.key, this.api, this.loader, this.saver});

  final BodyMetricsApi? api;

  /// 测试时可注入数据；为空时走 [BodyMetricsApi.listMine]。
  final Future<List<BodyMetrics>> Function()? loader;

  /// 测试时可注入保存逻辑；为空时走 [BodyMetricsApi.saveMine]。
  final Future<void> Function(double weightKg, double? bodyFatPct)? saver;

  @override
  State<BodyMetricsPage> createState() => _BodyMetricsPageState();
}

class _BodyMetricsPageState extends State<BodyMetricsPage> {
  static const _gutter = 22.0;

  List<BodyMetrics> _records = const [];
  bool _loading = true;
  bool _showWeight = true;
  String? _error;

  BodyMetricsApi get _api => widget.api ?? BodyMetricsApi.instance;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final records = await (widget.loader?.call() ?? _api.listMine());
      if (!mounted) return;
      setState(() {
        _records = records;
        _loading = false;
      });
    } catch (error, stackTrace) {
      logUiError('加载身体数据失败', error, stackTrace);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  List<BodyMetrics> get _ascending {
    final list = [..._records];
    list.sort((a, b) {
      final left = a.recordDate ?? DateTime(1970);
      final right = b.recordDate ?? DateTime(1970);
      return left.compareTo(right);
    });
    return list;
  }

  BodyMetrics? get _latest {
    final list = _ascending;
    return list.isEmpty ? null : list.last;
  }

  /// 最近一条记录往前 30 天范围内最早的一条，用于「近 30 天下降/上升」。
  BodyMetrics? get _thirtyDayBaseline {
    final list = _ascending;
    if (list.isEmpty) return null;
    final latest = list.last;
    final latestDate = latest.recordDate;
    if (latestDate == null) return null;
    final latestDay = DateTime(
      latestDate.year,
      latestDate.month,
      latestDate.day,
    );
    final cutoff = latestDay.subtract(const Duration(days: 30));
    for (final record in list) {
      final date = record.recordDate;
      if (date == null) continue;
      final day = DateTime(date.year, date.month, date.day);
      if (!day.isBefore(cutoff) && day.isBefore(latestDay)) {
        return record;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _PageHeader(onBack: () => Navigator.of(context).pop()),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
      bottomNavigationBar: _RecordCta(onTap: _openRecordSheet),
    );
  }

  Future<void> _openRecordSheet() async {
    final latest = _latest;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RecordBodyMetricsSheet(
        initialWeight: latest?.weightKg?.toStringAsFixed(1) ?? '',
        initialBodyFat: latest?.bodyFatPct?.toStringAsFixed(1) ?? '',
        onSave: (weight, fat) async {
          final saver = widget.saver;
          if (saver != null) {
            await saver(weight, fat);
          } else {
            await _api.saveMine(weightKg: weight, bodyFatPct: fat);
          }
        },
      ),
    );
    if (saved == true && mounted) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('今日身体数据已保存')));
      }
    }
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _brand));
    }
    if (_error != null) {
      return _ErrorBody(message: _error!, onRetry: _load);
    }
    if (_records.isEmpty) {
      return const _EmptyBody();
    }
    return RefreshIndicator(
      color: _brand,
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          _gutter,
          16,
          _gutter,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          _buildCurrentCards(),
          const SizedBox(height: 14),
          _buildChartCard(),
          const SizedBox(height: 22),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '历史记录',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
              Text(
                '共 ${_records.length} 条',
                style: const TextStyle(color: _hint, fontSize: 10.5),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _HistoryCard(records: _ascending.reversed.toList()),
        ],
      ),
    );
  }

  Widget _buildCurrentCards() {
    final latest = _latest;
    final baseline = _thirtyDayBaseline;
    return Row(
      children: [
        Expanded(
          child: _CurrentCard(
            label: '当前体重',
            value: latest?.weightKg == null
                ? '—'
                : latest!.weightKg!.toStringAsFixed(1),
            unit: 'kg',
            delta: _delta(latest?.weightKg, baseline?.weightKg, 'kg'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _CurrentCard(
            label: '当前体脂率',
            value: latest?.bodyFatPct == null
                ? '—'
                : latest!.bodyFatPct!.toStringAsFixed(1),
            unit: '%',
            delta: _delta(latest?.bodyFatPct, baseline?.bodyFatPct, '%'),
          ),
        ),
      ],
    );
  }

  String _delta(double? current, double? baseline, String unit) {
    if (current == null || baseline == null) {
      return '近 30 天暂无对比';
    }
    final diff = current - baseline;
    if (diff.abs() < 0.05) {
      return '近 30 天持平';
    }
    final suffix = unit == '%' ? '%' : ' $unit';
    if (diff < 0) {
      return '近 30 天下降 ${diff.abs().toStringAsFixed(1)}$suffix';
    }
    return '近 30 天上升 ${diff.toStringAsFixed(1)}$suffix';
  }

  Widget _buildChartCard() {
    final data = _ascending.length > 8
        ? _ascending.sublist(_ascending.length - 8)
        : _ascending;
    final values = [
      for (final record in data)
        if ((_showWeight ? record.weightKg : record.bodyFatPct) != null)
          (_showWeight ? record.weightKg : record.bodyFatPct)!,
    ];
    final labels = [
      for (final record in data)
        if ((_showWeight ? record.weightKg : record.bodyFatPct) != null)
          _shortDate(record.recordDate),
    ];
    final color = _showWeight ? _brandInk : _blue;
    final labelStyle =
        Theme.of(context).textTheme.bodySmall ?? const TextStyle();

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: _cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '变化趋势',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              _MetricTab(
                label: '体重',
                selected: _showWeight,
                onTap: () => setState(() => _showWeight = true),
              ),
              const SizedBox(width: 6),
              _MetricTab(
                label: '体脂率',
                selected: !_showWeight,
                onTap: () => setState(() => _showWeight = false),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (values.isEmpty)
            const SizedBox(
              height: 150,
              child: Center(
                child: Text(
                  '暂无体脂率数据',
                  style: TextStyle(color: _hint, fontSize: 12),
                ),
              ),
            )
          else
            SizedBox(
              height: 168,
              width: double.infinity,
              child: CustomPaint(
                painter: _BodyChartPainter(
                  values: values,
                  labels: labels,
                  color: color,
                  unit: _showWeight ? 'kg' : '%',
                  labelStyle: labelStyle,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _shortDate(DateTime? date) {
    if (date == null) return '';
    return '${date.month}/${date.day}';
  }
}

// ────────────────────────────────────────────────────────────── 当前数据卡

class _CurrentCard extends StatelessWidget {
  const _CurrentCard({
    required this.label,
    required this.value,
    required this.unit,
    required this.delta,
  });

  final String label;
  final String value;
  final String unit;
  final String delta;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 14, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: _cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: _hint, fontSize: 11.5)),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                Text(
                  ' $unit',
                  style: const TextStyle(
                    color: _hint,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            delta,
            style: const TextStyle(
              color: _brandInk,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricTab extends StatelessWidget {
  const _MetricTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? _mint : _field,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: selected ? _brand : _line),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? _brandInk : _hint,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({required this.records});

  final List<BodyMetrics> records;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: _cardShadow,
      ),
      child: Column(
        children: [
          for (var i = 0; i < records.length; i++) ...[
            if (i > 0) const Divider(height: 1, thickness: 1, color: _line),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _dateLabel(records[i].recordDate),
                      style: const TextStyle(
                        color: _body,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Flexible(
                    child: Text(
                      records[i].weightKg == null
                          ? '—'
                          : '${records[i].weightKg!.toStringAsFixed(1)} kg',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 72,
                    child: Text(
                      records[i].bodyFatPct == null
                          ? '—'
                          : '体脂 ${records[i].bodyFatPct!.toStringAsFixed(1)}%',
                      textAlign: TextAlign.right,
                      style: const TextStyle(color: _hint, fontSize: 10.5),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _dateLabel(DateTime? date) {
    if (date == null) return '—';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final value = DateTime(date.year, date.month, date.day);
    final suffix = value == today ? ' · 今天' : '';
    return '${date.month}月${date.day}日$suffix';
  }
}

// ────────────────────────────────────────────────────────────── 折线图

class _BodyChartPainter extends CustomPainter {
  const _BodyChartPainter({
    required this.values,
    required this.labels,
    required this.color,
    required this.unit,
    required this.labelStyle,
  });

  final List<double> values;
  final List<String> labels;
  final Color color;
  final String unit;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    const left = 34.0;
    const right = 10.0;
    const top = 10.0;
    const bottom = 26.0;
    final rect = Rect.fromLTRB(
      left,
      top,
      size.width - right,
      size.height - bottom,
    );

    var min = values.reduce((a, b) => a < b ? a : b);
    var max = values.reduce((a, b) => a > b ? a : b);
    if ((max - min).abs() < 0.1) {
      min -= 0.5;
      max += 0.5;
    }
    final range = max - min;

    final gridPaint = Paint()
      ..color = _line
      ..strokeWidth = 1;
    for (var i = 0; i < 3; i++) {
      final y = rect.top + rect.height * i / 2;
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), gridPaint);
      final value = max - range * i / 2;
      _text(
        canvas,
        value.toStringAsFixed(unit == '%' || range < 2 ? 1 : 0),
        Offset(0, y - 6),
        fontSize: 8.5,
        color: _hint,
      );
    }

    final points = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final x = values.length == 1
          ? rect.center.dx
          : rect.left + rect.width * i / (values.length - 1);
      final y = rect.bottom - rect.height * (values[i] - min) / range;
      points.add(Offset(x, y));
    }

    if (points.length > 1) {
      final linePath = Path()..moveTo(points.first.dx, points.first.dy);
      for (final point in points.skip(1)) {
        linePath.lineTo(point.dx, point.dy);
      }
      final areaPath = Path.from(linePath)
        ..lineTo(points.last.dx, rect.bottom)
        ..lineTo(points.first.dx, rect.bottom)
        ..close();
      canvas.drawPath(
        areaPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withAlpha(40), color.withAlpha(0)],
          ).createShader(rect),
      );
      canvas.drawPath(
        linePath,
        Paint()
          ..color = color
          ..strokeWidth = 2.2
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    for (var i = 0; i < points.length; i++) {
      final isLast = i == points.length - 1;
      canvas.drawCircle(
        points[i],
        isLast ? 4 : 3,
        Paint()..color = isLast ? color : Colors.white,
      );
      canvas.drawCircle(
        points[i],
        isLast ? 4 : 3,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    }

    if (labels.isNotEmpty) {
      _text(
        canvas,
        labels.first,
        Offset(rect.left, rect.bottom + 8),
        fontSize: 8.5,
        color: _hint,
      );
      _text(
        canvas,
        labels.last,
        Offset(rect.right - 24, rect.bottom + 8),
        fontSize: 8.5,
        color: _hint,
      );
    }
  }

  void _text(
    Canvas canvas,
    String value,
    Offset offset, {
    required double fontSize,
    required Color color,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: labelStyle.copyWith(color: color, fontSize: fontSize),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _BodyChartPainter oldDelegate) {
    return oldDelegate.values != values ||
        oldDelegate.color != color ||
        oldDelegate.labels != labels ||
        oldDelegate.labelStyle != labelStyle;
  }
}

// ────────────────────────────────────────────────────────────── 头部/状态

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + 10,
        left: 12,
        right: 22,
        bottom: 12,
      ),
      decoration: const BoxDecoration(
        gradient: _heroGradient,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Color(0xF20B1424),
            blurRadius: 40,
            offset: Offset(0, 22),
            spreadRadius: -30,
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            color: Colors.white,
            style: IconButton.styleFrom(
              fixedSize: const Size(38, 38),
              padding: EdgeInsets.zero,
              backgroundColor: const Color(0x14FFFFFF),
              side: const BorderSide(color: Color(0x33FFFFFF)),
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 10),
          const Text(
            '身体数据',
            style: TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyBody extends StatelessWidget {
  const _EmptyBody();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.monitor_weight_outlined,
                size: 28,
                color: _brandInk,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              '还没有身体数据',
              style: TextStyle(
                color: _ink,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '记录体重和体脂率后会在这里展示趋势',
              textAlign: TextAlign.center,
              style: TextStyle(color: _hint, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 34, color: _hint),
            const SizedBox(height: 12),
            const Text(
              '身体数据加载失败',
              style: TextStyle(
                color: _ink,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(color: _hint, fontSize: 11.5),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onRetry,
              style: FilledButton.styleFrom(
                backgroundColor: _brand,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('重新加载'),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecordCta extends StatelessWidget {
  const _RecordCta({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        22,
        10,
        22,
        MediaQuery.paddingOf(context).bottom + 10,
      ),
      decoration: const BoxDecoration(
        color: Color(0xF7FFFFFF),
        border: Border(top: BorderSide(color: _line)),
        boxShadow: [
          BoxShadow(
            color: Color(0x140E1726),
            blurRadius: 20,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: SizedBox(
        height: 50,
        child: FilledButton.icon(
          key: const Key('record-body-metrics'),
          onPressed: onTap,
          icon: const Icon(Icons.add_rounded, size: 19),
          label: const Text(
            '记录今日身体数据',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
          ),
          style: FilledButton.styleFrom(
            backgroundColor: _brand,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(15),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecordBodyMetricsSheet extends StatefulWidget {
  const _RecordBodyMetricsSheet({
    required this.initialWeight,
    required this.initialBodyFat,
    required this.onSave,
  });

  final String initialWeight;
  final String initialBodyFat;
  final Future<void> Function(double weightKg, double? bodyFatPct) onSave;

  @override
  State<_RecordBodyMetricsSheet> createState() =>
      _RecordBodyMetricsSheetState();
}

class _RecordBodyMetricsSheetState extends State<_RecordBodyMetricsSheet> {
  late final TextEditingController _weightController = TextEditingController(
    text: widget.initialWeight,
  );
  late final TextEditingController _fatController = TextEditingController(
    text: widget.initialBodyFat,
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _weightController.dispose();
    _fatController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final weight = double.tryParse(_weightController.text.trim());
    if (weight == null || weight <= 0 || weight > 300) {
      setState(() => _error = '请输入 1-300 kg 之间的体重');
      return;
    }
    double? fat;
    final fatText = _fatController.text.trim();
    if (fatText.isNotEmpty) {
      fat = double.tryParse(fatText);
      if (fat == null || fat < 0 || fat > 100) {
        setState(() => _error = '体脂率需在 0-100% 之间，或留空');
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(weight, fat);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error, stackTrace) {
      logUiError('保存今日身体数据失败', error, stackTrace);
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  String get _today {
    final now = DateTime.now();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '今天 · ${now.year}.$month.$day';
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
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            10,
            20,
            12 + MediaQuery.viewInsetsOf(context).bottom,
          ),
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
                  const Expanded(
                    child: Text(
                      '记录今日身体数据',
                      style: TextStyle(
                        color: _ink,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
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
              Text(
                _today,
                style: const TextStyle(color: _hint, fontSize: 11.5),
              ),
              const SizedBox(height: 18),
              const Text(
                '体重',
                style: TextStyle(
                  color: _ink,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 7),
              TextField(
                key: const Key('body-weight-field'),
                controller: _weightController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                style: const TextStyle(
                  color: _ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
                decoration: _fieldDecoration('例如 62.4', 'kg'),
              ),
              const SizedBox(height: 14),
              const Text(
                '体脂率（可选）',
                style: TextStyle(
                  color: _ink,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 7),
              TextField(
                key: const Key('body-fat-field'),
                controller: _fatController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                style: const TextStyle(
                  color: _ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
                decoration: _fieldDecoration('例如 24.8', '%'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(color: _danger, fontSize: 11.5),
                ),
              ],
              const SizedBox(height: 20),
              SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('save-body-metrics'),
                  onPressed: _saving ? null : _save,
                  style: FilledButton.styleFrom(
                    backgroundColor: _brand,
                    disabledBackgroundColor: _line,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(15),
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
                          '保存',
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

  InputDecoration _fieldDecoration(String hint, String suffix) {
    return InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: _hint, fontSize: 13),
      suffixText: suffix,
      suffixStyle: const TextStyle(
        color: _hint,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
      filled: true,
      fillColor: _field,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _brand, width: 1.4),
      ),
    );
  }
}

const _cardShadow = [
  BoxShadow(
    color: Color(0x330E1726),
    blurRadius: 16,
    offset: Offset(0, 8),
    spreadRadius: -14,
  ),
];

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);
const _danger = Color(0xFFE2534B);

const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
