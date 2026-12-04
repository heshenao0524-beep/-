import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../app/lumi_design.dart';

/// 通用网页容器：加载用户协议、隐私政策等外链页面。
///
/// 现在换成真正的 WebView，支持加载进度、加载失败重试和页内历史回退。
class WebLinkPage extends StatefulWidget {
  const WebLinkPage({super.key, required this.title, required this.url});

  final String title;
  final String url;

  @override
  State<WebLinkPage> createState() => _WebLinkPageState();
}

class _WebLinkPageState extends State<WebLinkPage> {
  late final WebViewController _controller;
  int _progress = 0;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            if (mounted) {
              setState(() => _progress = progress);
            }
          },
          onPageFinished: (_) {
            if (mounted) {
              setState(() => _progress = 100);
            }
          },
          onWebResourceError: (error) {
            // 只关心主文档加载失败，favicon 之类的子资源错误不打断正文。
            if (error.isForMainFrame == false) {
              return;
            }
            if (mounted) {
              setState(() => _failed = true);
            }
          },
        ),
      );
    _load();
  }

  void _load() {
    _controller.loadRequest(Uri.parse(widget.url));
  }

  void _reload() {
    setState(() {
      _failed = false;
      _progress = 0;
    });
    _load();
  }

  /// 先回退 WebView 内部历史，没有历史才退出页面。
  Future<void> _handleBack() async {
    if (!_failed && await _controller.canGoBack()) {
      await _controller.goBack();
      return;
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleBack();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          actions: [
            IconButton(
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
              onPressed: _reload,
            ),
          ],
        ),
        body: Column(
          children: [
            if (!_failed && _progress < 100)
              LinearProgressIndicator(
                value: _progress == 0 ? null : _progress / 100,
                minHeight: 2,
                backgroundColor: Lumi.subtle,
              ),
            Expanded(
              child: _failed
                  ? _buildError()
                  : WebViewWidget(controller: _controller),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 46, color: Lumi.inkMuted),
            const SizedBox(height: 14),
            const Text(
              '页面加载失败',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Lumi.ink,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '请检查网络后重试\n${widget.url}',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12.5, color: Lumi.inkSecondary),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: 180,
              child: LumiPrimaryButton(label: '重新加载', onPressed: _reload),
            ),
          ],
        ),
      ),
    );
  }
}
