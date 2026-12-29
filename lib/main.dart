import 'dart:async';
import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flex_seed_scheme/flex_seed_scheme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/pages/auth_page.dart';
import 'package:venera/pages/main_page.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/app_links.dart';
import 'package:window_manager/window_manager.dart';
import 'components/components.dart';
import 'components/background_tasks.dart';
import 'components/window_frame.dart';
import 'foundation/app.dart';
import 'foundation/appdata.dart';
import 'foundation/theme_colors.dart';
import 'headless.dart';
import 'init.dart';
import 'pages/project_notice.dart';

void main(List<String> args) {
  if (args.contains('--headless')) {
    runHeadlessMode(args);
    return;
  }
  if (runWebViewTitleBarWidget(args)) return;
  overrideIO(() {
    runZonedGuarded(
      () async {
        WidgetsFlutterBinding.ensureInitialized();
        if (Platform.isAndroid) {
          GestureBinding.instance.resamplingEnabled = true;
        }
        final initializationFailure = await init();
        runApp(MyApp(initializationFailure: initializationFailure));
        if (initializationFailure == null && App.isDesktop) {
          await windowManager.ensureInitialized();
          windowManager.waitUntilReadyToShow().then((_) async {
            await windowManager.setTitleBarStyle(
              TitleBarStyle.hidden,
              windowButtonVisibility: App.isMacOS,
            );
            if (App.isLinux) {
              await windowManager.setBackgroundColor(Colors.transparent);
            }
            await windowManager.setMinimumSize(const Size(500, 600));
            var placement = await WindowPlacement.loadFromFile();
            if (App.isLinux) {
              await windowManager.show();
              await placement.applyToWindow();
            } else {
              await placement.applyToWindow();
              await windowManager.show();
            }

            WindowPlacement.loop();
          });
        }
      },
      (error, stack) {
        Log.error("Unhandled Exception", error, stack);
      },
    );
  });
}

class MyApp extends StatefulWidget {
  const MyApp({this.initializationFailure, super.key});

  final InitializationFailure? initializationFailure;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  late InitializationFailure? _initializationFailure =
      widget.initializationFailure;

  @override
  void initState() {
    App.registerForceRebuild(forceRebuild);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    WidgetsBinding.instance.addObserver(this);
    _authenticated = appdata.settings['authorizationRequired'] != true;
    _tasksVisible.value = false;
    _scheduleStartup();
    _sourceUpdateTimer = Timer.periodic(const Duration(hours: 1), (_) {
      if (_startupCompleted && _initializationFailure == null) {
        checkSourceUpdates(automatic: true);
      }
    });
    super.initState();
  }

  bool _startupScheduled = false;
  bool _startupCompleted = false;

  void _scheduleStartup() {
    if (_startupScheduled ||
        _startupCompleted ||
        !_authenticated ||
        _initializationFailure != null) {
      return;
    }
    _startupScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!mounted) return;
        final acknowledged = await ProjectNoticeReceipt.isAcknowledged();
        if (!mounted || !_authenticated) return;
        if (!acknowledged) {
          await showProjectNotice(
            App.rootContext,
            acknowledgementRequired: true,
          );
        }
        if (!mounted || !_authenticated) return;
        _startupCompleted = true;
        setAppLinkNavigationReady(true);
        _tasksVisible.value = _authenticated;
        checkUpdates();
      } finally {
        _startupScheduled = false;
      }
    });
  }

  bool isAuthPageActive = false;
  final _tasksVisible = ValueNotifier<bool>(false);
  bool _authenticated = false;
  Timer? _sourceUpdateTimer;

  @override
  void dispose() {
    setAppLinkNavigationReady(false);
    _sourceUpdateTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _tasksVisible.dispose();
    super.dispose();
  }

  OverlayEntry? hideContentOverlay;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_initializationFailure == null && state == AppLifecycleState.resumed) {
      if (_startupCompleted) checkSourceUpdates(automatic: true);
      _tasksVisible.value = _authenticated && _startupCompleted;
    }
    if (_initializationFailure != null ||
        !App.isMobile ||
        !appdata.settings['authorizationRequired']) {
      return;
    }
    if (state == AppLifecycleState.inactive && hideContentOverlay == null) {
      _tasksVisible.value = false;
      hideContentOverlay = OverlayEntry(
        builder: (context) {
          return Positioned.fill(
            child: Container(
              width: double.infinity,
              height: double.infinity,
              color: App.rootContext.colorScheme.surface,
            ),
          );
        },
      );
      Overlay.of(App.rootContext).insert(hideContentOverlay!);
    } else if (hideContentOverlay != null &&
        state == AppLifecycleState.resumed) {
      hideContentOverlay!.remove();
      hideContentOverlay = null;
    }
    if (state == AppLifecycleState.hidden &&
        !isAuthPageActive &&
        !IO.isSelectingFiles) {
      isAuthPageActive = true;
      _authenticated = false;
      setAppLinkNavigationReady(false);
      _tasksVisible.value = false;
      App.rootContext.to(
        () => AuthPage(
          onSuccessfulAuth: () {
            App.rootContext.pop();
            isAuthPageActive = false;
            _authenticated = true;
            setAppLinkNavigationReady(_startupCompleted);
            _tasksVisible.value = _startupCompleted;
            _scheduleStartup();
          },
        ),
      );
    }
    super.didChangeAppLifecycleState(state);
  }

  void forceRebuild() {
    void rebuild(Element el) {
      el.markNeedsBuild();
      el.visitChildren(rebuild);
    }

    (context as Element).visitChildren(rebuild);
    setState(() {});
  }

  Color translateColorSetting() => resolveThemeColor(
    appdata.settings['color'],
    appdata.settings['customThemeColor'],
  );

  ThemeData getTheme(
    Color primary,
    Color? secondary,
    Color? tertiary,
    Brightness brightness,
  ) {
    String? font;
    List<String>? fallback;
    if (App.isLinux || App.isWindows) {
      font = 'Noto Sans CJK';
      fallback = [
        'Segoe UI',
        'Noto Sans SC',
        'Noto Sans TC',
        'Noto Sans',
        'Microsoft YaHei',
        'PingFang SC',
        'Arial',
        'sans-serif',
      ];
    }
    return ThemeData(
      colorScheme: SeedColorScheme.fromSeeds(
        primaryKey: primary,
        secondaryKey: secondary,
        tertiaryKey: tertiary,
        brightness: brightness,
        tones: FlexTones.vividBackground(brightness),
      ),
      fontFamily: font,
      fontFamilyFallback: fallback,
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget home;
    if (_initializationFailure != null) {
      home = InitializationFailurePage(
        failure: _initializationFailure!,
        onRetry: () async {
          final failure = await init();
          if (!mounted) return;
          setState(() => _initializationFailure = failure);
          if (failure == null) {
            _authenticated = appdata.settings['authorizationRequired'] != true;
            _tasksVisible.value = _authenticated && _startupCompleted;
            _scheduleStartup();
          }
        },
      );
    } else if (appdata.settings['authorizationRequired']) {
      home = AuthPage(
        onSuccessfulAuth: () {
          _authenticated = true;
          _tasksVisible.value = _startupCompleted;
          App.rootContext.toReplacement(() => const MainPage());
          _scheduleStartup();
        },
      );
    } else {
      home = const MainPage();
    }
    return DynamicColorBuilder(
      builder: (light, dark) {
        Color? primary, secondary, tertiary;
        if (appdata.settings['color'] != 'system' ||
            light == null ||
            dark == null) {
          primary = translateColorSetting();
        } else {
          primary = light.primary;
          secondary = light.secondary;
          tertiary = light.tertiary;
        }
        return MaterialApp(
          title: "Venera Prime",
          home: home,
          debugShowCheckedModeBanner: false,
          theme: getTheme(primary, secondary, tertiary, Brightness.light),
          navigatorKey: App.rootNavigatorKey,
          darkTheme: getTheme(primary, secondary, tertiary, Brightness.dark),
          themeMode: switch (appdata.settings['theme_mode']) {
            'light' => ThemeMode.light,
            'dark' => ThemeMode.dark,
            _ => ThemeMode.system,
          },
          color: Colors.transparent,
          localizationsDelegates: [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          locale: () {
            var lang = appdata.settings['language'];
            if (lang == 'system') {
              return null;
            }
            return switch (lang) {
              'zh-CN' => const Locale('zh', 'CN'),
              'zh-TW' => const Locale('zh', 'TW'),
              'en-US' => const Locale('en'),
              _ => null,
            };
          }(),
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('zh', 'TW'),
            Locale('en'),
          ],
          builder: (context, widget) {
            ErrorWidget.builder = (details) {
              Log.error(
                "Unhandled Exception",
                "${details.exception}\n${details.stack}",
              );
              return Material(
                child: Center(child: Text(details.exception.toString())),
              );
            };
            if (widget != null) {
              /// 如果无法检测到状态栏高度设定指定高度
              /// https://github.com/flutter/flutter/issues/161086
              var isPaddingCheckError =
                  MediaQuery.of(context).viewPadding.top <= 0 ||
                  MediaQuery.of(context).viewPadding.top > 200;

              widget = OverlayWidget(widget);
              widget = ListenableBuilder(
                listenable: Listenable.merge([_tasksVisible, appdata.settings]),
                child: widget,
                builder: (context, child) => BackgroundTaskOverlay(
                  enabled:
                      _tasksVisible.value &&
                      _initializationFailure == null &&
                      appdata.settings['showBackgroundTaskButton'] != false,
                  child: child!,
                ),
              );
              if (isPaddingCheckError && Platform.isAndroid) {
                widget = MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    viewPadding: EdgeInsets.fromLTRB(
                      MediaQuery.of(context).viewPadding.left,
                      15,
                      MediaQuery.of(context).viewPadding.right,
                      15,
                    ),
                    padding: EdgeInsets.fromLTRB(
                      MediaQuery.of(context).padding.left,
                      15,
                      MediaQuery.of(context).padding.right,
                      15,
                    ),
                  ),
                  child: widget,
                );
              }

              if (App.isDesktop) {
                widget = Shortcuts(
                  shortcuts: {
                    LogicalKeySet(LogicalKeyboardKey.escape):
                        VoidCallbackIntent(App.pop),
                  },
                  child: MouseBackDetector(
                    onTapDown: App.pop,
                    child: WindowFrame(widget),
                  ),
                );
              }
              return _SystemUiProvider(
                Material(
                  color: App.isLinux ? Colors.transparent : null,
                  child: widget,
                ),
              );
            }
            throw ('widget is null');
          },
        );
      },
    );
  }
}

class InitializationFailurePage extends StatefulWidget {
  const InitializationFailurePage({
    required this.failure,
    required this.onRetry,
    super.key,
  });

  final InitializationFailure failure;
  final Future<void> Function() onRetry;

  @override
  State<InitializationFailurePage> createState() =>
      _InitializationFailurePageState();
}

class _InitializationFailurePageState extends State<InitializationFailurePage> {
  bool _retrying = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Initialization failed')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Icons.error_outline,
                  size: 56,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: 16),
                Text(
                  'Venera could not open its core data. Your existing data was left in place.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                Text(
                  '${widget.failure.stage}: ${widget.failure.error}',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _retrying
                      ? null
                      : () async {
                          setState(() => _retrying = true);
                          await widget.onRetry();
                          if (mounted) setState(() => _retrying = false);
                        },
                  icon: _retrying
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                  label: Text(_retrying ? 'Retrying...' : 'Retry'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SystemUiProvider extends StatelessWidget {
  const _SystemUiProvider(this.child);

  final Widget child;

  @override
  Widget build(BuildContext context) {
    var brightness = Theme.of(context).brightness;
    SystemUiOverlayStyle systemUiStyle;
    if (brightness == Brightness.light) {
      systemUiStyle = SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
      );
    } else {
      systemUiStyle = SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemUiStyle,
      child: child,
    );
  }
}
