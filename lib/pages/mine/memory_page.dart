import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_session.dart';
import '../../app/modal.dart';
import '../../memory/memory_provider.dart';
import '../../memory/memory_service.dart';

/// 记忆设置页：开关、说明、教练记住的内容（可单条删除、可全部清除）。
///
/// 记忆默认开启。关闭后教练不再保存新内容，也不使用已有内容；已有内容不会被删除，
/// 重新开启后继续可用。
class MemoryPage extends StatefulWidget {
  const MemoryPage({super.key, this.service});

  /// 测试或预览时注入；默认取当前登录用户的记忆。
  final MemoryService? service;

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  MemoryService? _service;
  bool _loading = true;
  bool _enabled = true;
  bool _busy = false;
  List<MemoryEntry> _entries = const [];
  String? _error;

  MemoryService get _svc => _service!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_service == null) {
      _service =
          widget.service ??
          MemoryProvider.forUser(AppSessionScope.of(context).id);
      MemoryProvider.syncTick.addListener(_onSynced);
      _reload();
    }
  }

  /// 后台同步带来了新内容：重新读取，不弹加载圈。
  void _onSynced() {
    if (mounted) _reload();
  }

  @override
  void dispose() {
    MemoryProvider.syncTick.removeListener(_onSynced);
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final enabled = await _svc.isEnabled();
      final entries = await _svc.entries();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _entries = entries;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      // 已经有内容时（后台同步刷新失败），保留现有内容，不把页面换成错误页。
      if (!_loading && _error == null) return;
      setState(() {
        _loading = false;
        _error = '我这会儿没读到记忆，过一会儿再试';
      });
    }
  }

  Future<void> _toggle(bool value) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _enabled = value; // 先反馈，失败再回滚
    });
    try {
      await _svc.setEnabled(value);
    } catch (_) {
      if (mounted) {
        setState(() => _enabled = !value);
        Modal.of(context).msg('这次没存上，再试一次');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(MemoryEntry e) async {
    try {
      await _svc.removeEntry(e);
      await _reload();
    } catch (_) {
      if (mounted) Modal.of(context).msg('这次没删掉，再试一次');
    }
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除全部记忆'),
        content: const Text('我记住的偏好和身体状况会被删掉，找不回来。训练记录不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: _danger),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _svc.clear();
      await _reload();
    } catch (_) {
      if (mounted) Modal.of(context).msg('这次没清掉，再试一次');
    }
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
            _Header(onBack: () => Navigator.of(context).maybePop()),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? _ErrorView(message: _error!, onRetry: _reload)
                  : _content(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content() {
    return ListView(
      padding: EdgeInsets.fromLTRB(
        18,
        16,
        18,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        _switchCard(),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
          child: Text(
            '开启后，Lina 会记住你告诉她的偏好和身体状况，并在之后的训练、聊天和通话里用上，'
            '让指导更贴合你。以下是她记住的内容，你可以随时删除。',
            key: const ValueKey('memory-desc'),
            style: const TextStyle(fontSize: 13, height: 1.6, color: _hint),
          ),
        ),
        const SizedBox(height: 18),
        if (!_enabled)
          _hintBlock(
            Icons.pause_circle_outline,
            '记忆已关闭',
            '关闭期间不会保存新内容，Lina 也不会使用已记住的内容。重新开启后继续可用。',
            key: 'memory-off',
          ),
        if (_entries.isEmpty && _enabled) _empty(),
        if (_entries.isNotEmpty) ...[
          for (final e in _entries) _entryTile(e),
          const SizedBox(height: 16),
          Center(
            child: TextButton(
              key: const ValueKey('memory-clear'),
              onPressed: _clearAll,
              style: TextButton.styleFrom(foregroundColor: _danger),
              child: const Text('清除全部记忆'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _switchCard() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(22),
    ),
    child: Row(
      children: [
        const Icon(Icons.psychology_outlined, size: 26, color: _ink),
        const SizedBox(width: 14),
        const Expanded(
          child: Text(
            '记忆',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: _ink,
            ),
          ),
        ),
        Switch(
          key: const ValueKey('memory-switch'),
          value: _enabled,
          onChanged: _busy ? null : _toggle,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFF34C759),
        ),
      ],
    ),
  );

  Widget _empty() => Padding(
    padding: const EdgeInsets.only(top: 90),
    child: Column(
      key: const ValueKey('memory-empty'),
      children: [
        const Text('✨', style: TextStyle(fontSize: 54)),
        const SizedBox(height: 26),
        const Text(
          '你告诉 Lina 的偏好和身体状况会展示在这里。\n比如“组中少说点”“最近膝盖不舒服”。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 15, height: 1.6, color: _hint),
        ),
      ],
    ),
  );

  Widget _hintBlock(IconData icon, String title, String body, {String? key}) =>
      Container(
        key: key == null ? null : ValueKey(key),
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: _hint),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    body,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: _hint,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _entryTile(MemoryEntry e) {
    final isBody = e.kind == MemoryKind.bodyStatus;
    return Container(
      key: ValueKey('memory-entry-${e.kind.name}-${e.text}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(16, 12, 6, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: isBody ? const Color(0xFFFFF1E0) : const Color(0xFFE8F5EE),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              isBody ? '身体' : '偏好',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: isBody
                    ? const Color(0xFFB26A00)
                    : const Color(0xFF00A87A),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.text,
                  style: const TextStyle(
                    fontSize: 15,
                    color: _ink,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _date(e.at),
                  style: const TextStyle(fontSize: 12, color: _hint),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '删除',
            onPressed: () => _remove(e),
            icon: const Icon(Icons.close, size: 18, color: _hint),
          ),
        ],
      ),
    );
  }

  static String _date(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

class _Header extends StatelessWidget {
  const _Header({required this.onBack});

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
        gradient: LinearGradient(
          colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
          stops: [0, 0.58, 1],
          begin: Alignment(-0.2, -1),
          end: Alignment(0.2, 1),
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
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
            '记忆',
            style: TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(message, style: const TextStyle(color: _hint)),
        const SizedBox(height: 12),
        TextButton(onPressed: onRetry, child: const Text('重试')),
      ],
    ),
  );
}

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _hint = Color(0xFF97A5BB);
const _danger = Color(0xFFF2495C);
