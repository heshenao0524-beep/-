import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/user_feedback_api.dart';
import '../../models/user_feedback.dart';
import '../../utils/media_url.dart';
import '../../utils/ui.dart';

/// 我的反馈：查看历史反馈的处理状态与官方回复。
///
/// 对接 `GET /app/monitor/feedback/mine`（分页，支持 status 过滤）。
class FeedbackListPage extends StatefulWidget {
  const FeedbackListPage({super.key, this.api});

  /// 反馈接口，默认走 [UserFeedbackApi.instance]；测试时可以注入假实现。
  final UserFeedbackApi? api;

  @override
  State<FeedbackListPage> createState() => _FeedbackListPageState();
}

class _FeedbackListPageState extends State<FeedbackListPage> {
  static const _gutter = 22.0;
  static const _pageSize = 10;

  static const _statusOptions = [
    (null, '全部'),
    ('pending', '待处理'),
    ('processing', '处理中'),
    ('resolved', '已处理'),
  ];

  final _scrollController = ScrollController();

  List<UserFeedback> _items = const [];
  int _total = 0;
  int _pageNum = 1;
  bool _hasMore = true;

  bool _loadingFirst = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  String? _error;
  String? _status;

  UserFeedbackApi get _api => widget.api ?? UserFeedbackApi.instance;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadFirstPage();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadFirstPage() async {
    setState(() {
      _loadingFirst = true;
      _loadMoreFailed = false;
    });
    try {
      final page = await _api.listMine(
        status: _status,
        pageNum: 1,
        pageSize: _pageSize,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _items = page.rows;
        _total = page.total;
        _pageNum = 1;
        _hasMore = _items.length < _total;
        _loadingFirst = false;
        _error = null;
      });
    } catch (error, stackTrace) {
      logUiError('加载我的反馈失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingFirst = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loadingFirst || !_hasMore) {
      return;
    }
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final nextPage = _pageNum + 1;
      final page = await _api.listMine(
        status: _status,
        pageNum: nextPage,
        pageSize: _pageSize,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _items = [..._items, ...page.rows];
        _total = page.total;
        _pageNum = nextPage;
        _hasMore = _items.length < _total;
        _loadingMore = false;
      });
    } catch (error, stackTrace) {
      logUiError('加载更多反馈失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  void _selectStatus(String? status) {
    if (_status == status) {
      return;
    }
    setState(() {
      _status = status;
      _items = const [];
      _total = 0;
      _hasMore = true;
      _error = null;
    });
    _loadFirstPage();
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
            Expanded(
              child: RefreshIndicator(
                onRefresh: _loadFirstPage,
                color: _brandInk,
                child: CustomScrollView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(
                        _gutter,
                        16,
                        _gutter,
                        0,
                      ),
                      sliver: SliverToBoxAdapter(child: _buildFilterCard()),
                    ),
                    ..._buildContentSlivers(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterCard() {
    final summary = _loadingFirst ? '正在加载…' : '共 $_total 条反馈';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D0E1726),
            blurRadius: 20,
            offset: Offset(0, 8),
            spreadRadius: -16,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '处理状态',
            style: TextStyle(
              color: _ink,
              fontSize: 15,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in _statusOptions)
                _FilterChip(
                  label: option.$2,
                  selected: _status == option.$1,
                  onTap: () => _selectStatus(option.$1),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(summary, style: const TextStyle(color: _hint, fontSize: 11.5)),
        ],
      ),
    );
  }

  List<Widget> _buildContentSlivers() {
    if (_loadingFirst) {
      return const [
        SliverFillRemaining(hasScrollBody: false, child: _LoadingView()),
      ];
    }
    if (_error != null && _items.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _ErrorView(message: _error!, onRetry: _loadFirstPage),
        ),
      ];
    }
    if (_items.isEmpty) {
      return const [
        SliverFillRemaining(hasScrollBody: false, child: _EmptyView()),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(_gutter, 14, _gutter, 0),
        sliver: SliverList.builder(
          itemCount: _items.length,
          itemBuilder: (context, index) =>
              _FeedbackCard(feedback: _items[index]),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _gutter,
            4,
            _gutter,
            24 + MediaQuery.paddingOf(context).bottom,
          ),
          child: _ListFooter(
            loading: _loadingMore,
            failed: _loadMoreFailed,
            hasMore: _hasMore,
            onLoadMore: _loadMore,
          ),
        ),
      ),
    ];
  }
}

// ────────────────────────────────────────────────────────────── 深色返回栏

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
            '我的反馈',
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

// ────────────────────────────────────────────────────────────── 筛选

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          color: selected ? _mint : _field,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? _brand : _line,
            width: selected ? 1.4 : 1.2,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? _brandInk : _body,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 反馈卡片

class _FeedbackCard extends StatelessWidget {
  const _FeedbackCard({required this.feedback});

  final UserFeedback feedback;

  @override
  Widget build(BuildContext context) {
    final status = _statusStyle(feedback.status);
    final contact = (feedback.contact ?? '').trim();
    final createdAt = feedback.createdAt;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x330E1726),
            blurRadius: 16,
            offset: Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Tag(
                label: feedback.typeLabel,
                color: _brandInk,
                background: _mint,
              ),
              const SizedBox(width: 8),
              _Tag(
                label: status.label,
                color: status.color,
                background: status.background,
              ),
              const Spacer(),
              if (createdAt != null)
                Text(
                  _formatDateTime(createdAt),
                  style: const TextStyle(color: _hint, fontSize: 11),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            feedback.content,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: _body, fontSize: 12.5, height: 1.5),
          ),
          if (contact.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.phone_outlined, size: 13, color: _hint),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '联系方式：$contact',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _hint, fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
          if (feedback.images.isNotEmpty) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 52,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: feedback.images.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) =>
                    _FeedbackImage(url: feedback.images[index]),
              ),
            ),
          ],
          if (feedback.hasReply) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
              decoration: BoxDecoration(
                color: _field,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.support_agent_rounded,
                        size: 14,
                        color: _brandInk,
                      ),
                      const SizedBox(width: 5),
                      const Text(
                        '官方回复',
                        style: TextStyle(
                          color: _brandInk,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      if (feedback.repliedAt != null)
                        Text(
                          _formatDateTime(feedback.repliedAt!),
                          style: const TextStyle(color: _hint, fontSize: 10.5),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    feedback.reply ?? '',
                    style: const TextStyle(
                      color: _body,
                      fontSize: 12,
                      height: 1.5,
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
}

class _FeedbackImage extends StatelessWidget {
  const _FeedbackImage({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        resolveMediaUrl(url),
        width: 52,
        height: 52,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Container(
          width: 52,
          height: 52,
          color: _field,
          child: const Icon(
            Icons.broken_image_outlined,
            size: 18,
            color: _hint,
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.label,
    required this.color,
    required this.background,
  });

  final String label;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          height: 1.1,
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 列表状态

class _ListFooter extends StatelessWidget {
  const _ListFooter({
    required this.loading,
    required this.failed,
    required this.hasMore,
    required this.onLoadMore,
  });

  final bool loading;
  final bool failed;
  final bool hasMore;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (failed) {
      return Center(
        child: TextButton(
          onPressed: onLoadMore,
          style: TextButton.styleFrom(foregroundColor: _brandInk),
          child: const Text('加载失败，点击重试'),
        ),
      );
    }
    if (hasMore) {
      return Center(
        child: TextButton(
          onPressed: onLoadMore,
          style: TextButton.styleFrom(foregroundColor: _brandInk),
          child: const Text('加载更多'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Text('没有更多了', style: TextStyle(color: _hint, fontSize: 11.5)),
      ),
    );
  }
}

class _LoadingView extends StatelessWidget {
  const _LoadingView();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 40),
      child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: const BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.feedback_outlined,
                color: _brandInk,
                size: 24,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '还没有反馈记录',
              style: TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '提交反馈后，可以在这里查看处理进度',
              style: TextStyle(color: _hint, fontSize: 11.5),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: const BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.cloud_off_rounded,
                color: _brandInk,
                size: 24,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '反馈记录加载失败',
              style: TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _hint, fontSize: 11.5, height: 1.4),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(
                foregroundColor: _brandInk,
                side: const BorderSide(color: _line),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 工具

String _formatDateTime(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '${date.year}-$month-$day $hour:$minute';
}

({String label, Color color, Color background}) _statusStyle(String status) {
  switch (status) {
    case 'processing':
      return (label: '处理中', color: _warning, background: _warningBg);
    case 'resolved':
      return (label: '已处理', color: _success, background: _successBg);
    default:
      return (label: '待处理', color: _hint, background: _field);
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _success = Color(0xFF16A34A);
const _successBg = Color(0xFFE8F7EC);
const _warning = Color(0xFFE28A16);
const _warningBg = Color(0xFFFFF4E6);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);

/// 深色 Hero：与首页 / 我的 / 训练计划保持同一套角度与色阶。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
