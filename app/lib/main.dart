import 'package:longjs_linkhub/plans.dart' as shared;
import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app_state.dart';
import 'smoke.dart';
import 'ui/common.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final smoke = args.where((a) => a.startsWith('--smoke-test=')).firstOrNull;
  if (smoke != null) {
    await runSmokeTest(smoke.substring('--smoke-test='.length));
    return;
  }
  final modelTest = args.where((a) => a.startsWith('--model-test=')).firstOrNull;
  if (modelTest != null) {
    await runModelTest(modelTest.substring('--model-test='.length), args);
    return;
  }
  AppState state;
  try {
    state = await AppState.create();
  } catch (e, st) {
    runApp(StartupError('$e\n\n$st'));
    return;
  }
  runApp(ChangeNotifierProvider<AppState>.value(value: state, child: const LitDeskApp()));
  if (Platform.isWindows || Platform.isMacOS) {
    // Windows 上第一次启动的链接和之后别的软件转过来的链接都从这里来
    AppLinks().uriLinkStream.listen((u) => state.handleLink('$u'));
  } else {
    for (final a in args) {
      if (a.toLowerCase().startsWith('litdesk:')) WidgetsBinding.instance.addPostFrameCallback((_) => state.handleLink(a));
    }
  }
  unawaited(state.startBackground());
}

class LitDeskApp extends StatelessWidget {
  const LitDeskApp({super.key});

  @override
  Widget build(BuildContext context) {
    final mode = context.select<AppState, String>((s) => s.themeMode);
    return MaterialApp(
      title: 'LitDesk',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: messengerKey,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: switch (mode) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: shared.PlanFrame(
        root: context.select<AppState, String>((s) => s.linkageEnabled ? s.linkHubDir : ''),
        child: const AppShell(),
      ),
    );
  }
}

class StartupError extends StatelessWidget {
  const StartupError(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('LitDesk 启动失败', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              SelectableText(message, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ],
          ),
        ),
      ),
    ),
  );
}
