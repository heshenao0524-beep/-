import 'package:flutter/material.dart';

import '../../app/cache.dart';
import '../../app/lumi_design.dart';
import '../../app/modal.dart';
import '../../utils/ui.dart';

enum _CacheType { local, session }

class CacheListPage extends StatefulWidget {
  const CacheListPage({super.key});

  @override
  State<CacheListPage> createState() => _CacheListPageState();
}

class _CacheListPageState extends State<CacheListPage> {
  _CacheType _cacheType = _CacheType.local;
  List<_CacheEntry> _entries = const [];
  bool _isLoading = true;

  CacheStore get _cache =>
      _cacheType == _CacheType.local ? Cache.local : Cache.session;

  @override
  void initState() {
    super.initState();
    _loadEntries();
  }

  Future<void> _loadEntries() async {
    setState(() => _isLoading = true);
    try {
      final keys = (await _cache.keys()).toList()..sort();
      final entries = await Future.wait(
        keys.map((key) async => _CacheEntry(key, await _cache.get(key))),
      );
      if (mounted) {
        setState(() => _entries = entries);
      }
    } catch (error, stackTrace) {
      if (mounted) {
        await _showError('加载缓存列表失败', error, stackTrace);
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _editEntry([_CacheEntry? entry]) async {
    final result = await Modal.of(
      context,
    ).dialog<_CacheEntry>(builder: (_) => _CacheEditorDialog(entry: entry));

    if (result == null || !mounted) {
      return;
    }

    try {
      await _cache.set(result.key, result.value ?? '');
      await _loadEntries();
      if (mounted) {
        Modal.of(context).msgSuccess('缓存已保存');
      }
    } catch (error, stackTrace) {
      if (mounted) {
        await _showError('保存缓存失败', error, stackTrace);
      }
    }
  }

  Future<void> _deleteEntry(_CacheEntry entry) async {
    final shouldDelete = await Modal.of(
      context,
    ).confirm('确定删除“${entry.key}”吗？', title: '删除缓存', confirmText: '删除');
    if (!shouldDelete || !mounted) {
      return;
    }

    try {
      await _cache.remove(entry.key);
      await _loadEntries();
      if (mounted) {
        Modal.of(context).msgSuccess('缓存已删除');
      }
    } catch (error, stackTrace) {
      if (mounted) {
        await _showError('删除缓存失败', error, stackTrace);
      }
    }
  }

  Future<void> _showError(
    String operation,
    Object error,
    StackTrace stackTrace,
  ) {
    logUiError(operation, error, stackTrace);
    return Modal.of(context).alertError(error.toString(), title: operation);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Lumi.canvas,
      appBar: AppBar(
        backgroundColor: Lumi.canvas,
        scrolledUnderElevation: 0,
        title: const Text('缓存列表'),
        actions: [
          IconButton(
            onPressed: _loadEntries,
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _editEntry,
        backgroundColor: Lumi.ctaBottom,
        foregroundColor: Lumi.ctaInk,
        shape: const StadiumBorder(),
        icon: const Icon(Icons.add),
        label: const Text('新增缓存'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SegmentedButton<_CacheType>(
              segments: const [
                ButtonSegment(
                  value: _CacheType.local,
                  icon: Icon(Icons.storage_outlined),
                  label: Text('本地缓存'),
                ),
                ButtonSegment(
                  value: _CacheType.session,
                  icon: Icon(Icons.memory_outlined),
                  label: Text('会话缓存'),
                ),
              ],
              selected: {_cacheType},
              onSelectionChanged: (selection) {
                setState(() => _cacheType = selection.first);
                _loadEntries();
              },
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _entries.isEmpty
                ? const Center(child: Text('暂无缓存数据'))
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 92),
                    itemCount: _entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final entry = _entries[index];
                      return Container(
                        decoration: Lumi.cardDecoration(),
                        child: ListTile(
                          title: Text(
                            entry.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            entry.value ?? '',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _editEntry(entry),
                          trailing: PopupMenuButton<_CacheAction>(
                            onSelected: (action) {
                              switch (action) {
                                case _CacheAction.edit:
                                  _editEntry(entry);
                                case _CacheAction.delete:
                                  _deleteEntry(entry);
                              }
                            },
                            itemBuilder: (context) => const [
                              PopupMenuItem(
                                value: _CacheAction.edit,
                                child: Text('编辑'),
                              ),
                              PopupMenuItem(
                                value: _CacheAction.delete,
                                child: Text('删除'),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _CacheEntry {
  const _CacheEntry(this.key, this.value);

  final String key;
  final String? value;
}

class _CacheEditorDialog extends StatefulWidget {
  const _CacheEditorDialog({this.entry});

  final _CacheEntry? entry;

  @override
  State<_CacheEditorDialog> createState() => _CacheEditorDialogState();
}

class _CacheEditorDialogState extends State<_CacheEditorDialog> {
  late final TextEditingController _keyController = TextEditingController(
    text: widget.entry?.key ?? '',
  );
  late final TextEditingController _valueController = TextEditingController(
    text: widget.entry?.value ?? '',
  );

  @override
  void dispose() {
    _keyController.dispose();
    _valueController.dispose();
    super.dispose();
  }

  void _save() {
    final key = _keyController.text.trim();
    if (key.isEmpty) {
      Modal.of(context).msgWarning('请输入缓存键');
      return;
    }
    Navigator.of(context).pop(_CacheEntry(key, _valueController.text));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.entry == null ? '新增缓存' : '编辑缓存'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _keyController,
              readOnly: widget.entry != null,
              decoration: const InputDecoration(labelText: '缓存键'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _valueController,
              maxLines: 4,
              minLines: 1,
              decoration: const InputDecoration(labelText: '缓存值'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

enum _CacheAction { edit, delete }
