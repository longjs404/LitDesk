import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import 'compare/home.dart';
import 'library_page.dart';
import 'search_page.dart';
import 'settings_page.dart';

class AppShell extends StatelessWidget {
  const AppShell({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final pages = NavPage.values;
    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: pages.indexOf(app.page),
            onDestinationSelected: (i) => app.go(pages[i]),
            labelType: NavigationRailLabelType.all,
            minWidth: 72,
            leading: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 12),
              child: Column(
                children: [
                  Image.asset('assets/icon/app_icon.png', width: 32, height: 32),
                  const SizedBox(height: 4),
                  Text('LitDesk', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: cs.primary)),
                ],
              ),
            ),
            destinations: [
              const NavigationRailDestination(icon: Icon(Icons.library_books_outlined), selectedIcon: Icon(Icons.library_books), label: Text('文献库')),
              const NavigationRailDestination(icon: Icon(Icons.search), label: Text('检索')),
              NavigationRailDestination(
                icon: Badge(isLabelVisible: app.basket.isNotEmpty, label: Text('${app.basket.length}'), child: const Icon(Icons.table_chart_outlined)),
                selectedIcon: Badge(isLabelVisible: app.basket.isNotEmpty, label: Text('${app.basket.length}'), child: const Icon(Icons.table_chart)),
                label: const Text('对比'),
              ),
              const NavigationRailDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: Text('设置')),
            ],
            trailing: Expanded(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(padding: const EdgeInsets.only(bottom: 12), child: _SyncButton(app: app)),
              ),
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              children: [
                if (app.sync.running) _SyncBar(status: app.sync),
                if (app.lastSyncError.isNotEmpty)
                  MaterialBanner(
                    content: Text('同步没有完成：${app.lastSyncError}'),
                    leading: Icon(Icons.error_outline, color: cs.error),
                    actions: [
                      TextButton(onPressed: () => app.go(NavPage.settings), child: const Text('去设置')),
                      TextButton(onPressed: () => app.runSync(), child: const Text('重试')),
                    ],
                  ),
                Expanded(
                  child: IndexedStack(
                    index: pages.indexOf(app.page),
                    children: const [LibraryPage(), SearchPage(), CompareHomePage(), SettingsPage()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncButton extends StatelessWidget {
  const _SyncButton({required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final stats = app.lastSyncStats;
    final tip = app.sync.running
        ? '正在同步：${app.sync.stage}'
        : stats.isEmpty
        ? '从 EndNote 同步'
        : '从 EndNote 同步\n上次：${stats['active'] ?? '?'} 篇，新增 ${stats['new'] ?? 0}，更新 ${stats['updated'] ?? 0}';
    return Tooltip(
      message: tip,
      child: app.sync.running
          ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
          : IconButton(icon: const Icon(Icons.sync), onPressed: app.libraryConfigured ? () => app.runSync() : null),
    );
  }
}

class _SyncBar extends StatelessWidget {
  const _SyncBar({required this.status});

  final SyncStatus status;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      LinearProgressIndicator(value: status.fraction, minHeight: 3),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Text('正在同步：${status.stage}', style: Theme.of(context).textTheme.bodySmall),
            if (status.total > 0) Text('  ${status.done}/${status.total}', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(width: 8),
            Expanded(
              child: Text(status.detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
        ),
      ),
    ],
  );
}
