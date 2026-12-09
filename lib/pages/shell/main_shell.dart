import '../../call/reminder_system.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_session.dart';
import '../../app/app_tabs.dart';
import '../../app/lumi_design.dart';
import '../../app/session_recovery.dart';
import '../../coach/coach_identity.dart';
import '../../coach/session_sync.dart';
import '../coach/ai_coach_page.dart';
import '../home/exercise_library_page.dart';
import '../home/home_page.dart';
import '../call/reminder_host.dart';
import '../mine/mine_page.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  Timer? _retry;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(SessionSync.retryPending());
    }
  }

  late int _currentIndex = AppTabs.index.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _retry = Timer.periodic(const Duration(minutes: 1), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(SessionSync.retryPending());
      }
    });
    AppTabs.index.addListener(_onTabChanged);
    // App 被杀恢复（§4.3）：进主界面后检查未完成会话，有就询问是否恢复。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(SessionSync.retryPending());
        unawaited(promptSessionRecovery(context));
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    AppTabs.index.removeListener(_onTabChanged);
    super.dispose();
  }

  void _onTabChanged() {
    final index = AppTabs.index.value;
    if (mounted && index != _currentIndex) {
      setState(() => _currentIndex = index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      const HomePage(),
      const ExerciseLibraryPage(),
      AiCoachPage(embedded: true, active: _currentIndex == AppTabs.coach),
      const MinePage(),
    ];

    String userId = '';
    try {
      userId = AppSessionScope.of(context).id;
    } catch (_) {}

    return ReminderHost(
      // 换账号时重建，让提醒和未接来电都归当前用户。
      key: ValueKey('reminder-host-$userId'),
      userId: userId,
      system: NativeReminderSystem.instance,
      child: Scaffold(
        body: IndexedStack(index: _currentIndex, children: pages),
        bottomNavigationBar: DecoratedBox(
          decoration: const BoxDecoration(
            color: Color(0xF0FFFFFF),
            border: Border(top: BorderSide(color: Lumi.hairline)),
          ),
          child: NavigationBar(
            height: 58,
            indicatorColor: Colors.transparent,
            backgroundColor: Colors.transparent,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            selectedIndex: _currentIndex,
            onDestinationSelected: (index) {
              // 切 Tab 时收起键盘，避免 AI 教练的输入框在别的页面还挂着焦点。
              FocusManager.instance.primaryFocus?.unfocus();
              AppTabs.index.value = index;
              setState(() => _currentIndex = index);
            },
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                selectedIcon: Icon(Icons.home),
                label: '首页',
              ),
              NavigationDestination(
                icon: Icon(Icons.fitness_center_outlined),
                selectedIcon: Icon(Icons.fitness_center),
                label: '动作库',
              ),
              NavigationDestination(
                icon: Icon(Icons.chat_bubble_outline_rounded),
                selectedIcon: Icon(Icons.chat_bubble_rounded),
                label: coachDisplayName,
              ),
              NavigationDestination(
                icon: Icon(Icons.person_outline),
                selectedIcon: Icon(Icons.person),
                label: '我的',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
