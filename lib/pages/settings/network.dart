part of 'settings_page.dart';

Future<int> _countSafStagingFiles() async {
  final dir = Directory(FilePath.join(App.cachePath, 'saf_download_staging'));
  if (!await dir.exists()) return 0;
  var count = 0;
  Future<void> walk(Directory current) async {
    await for (final entity in current.list(followLinks: false)) {
      if (entity is File) {
        count++;
      } else if (entity is Directory) {
        await walk(entity);
      }
    }
  }

  try {
    await walk(dir);
  } catch (e, s) {
    Log.warning('IO', 'Failed to inspect SAF staging directory: $e');
    Log.error('IO', e, s);
  }
  return count;
}

String _safDownloadModeLabel(String mode) {
  return mode == 'staging'
      ? 'Cache First, Batch Copy (Faster)'.tl
      : 'Direct Write (Default)'.tl;
}

/// Validates download queue state and prompts the user before switching
/// `appdata.settings['safDownloadMode']`. Returns `true` only when the switch
/// is safe and explicitly confirmed.
Future<bool> confirmSafDownloadModeChange(
  BuildContext context,
  String newMode,
) async {
  final currentMode =
      appdata.settings['safDownloadMode']?.toString() ?? 'direct';
  if (newMode == currentMode) return false;

  final ready = await LocalManager().ensureDownloadQueueReady();
  if (!context.mounted) return false;
  if (!ready) {
    context.showMessage(
      message: "${'Initialize comic sources'.tl}: ${'Failed'.tl}",
    );
    return false;
  }

  if (LocalManager().downloadingTasks.isNotEmpty) {
    context.showMessage(
      message:
          "Finish or cancel unfinished downloads before switching download mode."
              .tl,
    );
    return false;
  }

  final currentPath = LocalManager().path;
  final isSaf = currentPath.startsWith('android://');
  final targetLabel = _safDownloadModeLabel(newMode);
  final leftoverFiles = currentMode == 'staging' && newMode == 'direct'
      ? await _countSafStagingFiles()
      : 0;
  if (!context.mounted) return false;

  final String message;
  if (!isSaf) {
    final baseMessage =
        'Current library uses local internal storage (@path). SAF download mode only takes effect after switching to an external SAF folder. Switch to "@mode" anyway?'
            .tlParams({'path': currentPath, 'mode': targetLabel});
    if (leftoverFiles > 0) {
      final leftoverNotice =
          'Switch external storage download mode to "@mode"?\n\nDetected @files leftover staging files in cache. You can clear them in Debug settings -> Clean staging cache.'
              .tlParams({'mode': targetLabel, 'files': leftoverFiles})
              .split('\n\n')
              .last;
      message = '$baseMessage\n\n$leftoverNotice';
    } else {
      message = baseMessage;
    }
  } else if (leftoverFiles > 0) {
    message =
        'Switch external storage download mode to "@mode"?\n\nDetected @files leftover staging files in cache. You can clear them in Debug settings -> Clean staging cache.'
            .tlParams({'mode': targetLabel, 'files': leftoverFiles});
  } else {
    message =
        'Switch external storage download mode to "@mode"? This will apply to subsequent downloads.'
            .tlParams({'mode': targetLabel});
  }

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text("Switch SAF Download Mode".tl),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text("Cancel".tl),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text("Confirm".tl),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;
  if (LocalManager().downloadingTasks.isNotEmpty) {
    context.showMessage(
      message:
          "Finish or cancel unfinished downloads before switching download mode."
              .tl,
    );
    return false;
  }
  return true;
}

class NetworkSettings extends StatefulWidget {
  const NetworkSettings({super.key});

  @override
  State<NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<NetworkSettings> {
  @override
  Widget build(BuildContext context) {
    return SmoothCustomScrollView(
      cacheExtent: SettingsSearchScope.cacheExtentOf(context),
      slivers: [
        SliverAppbar(title: Text("Network".tl)),
        _PopupWindowSetting(
          title: "Proxy".tl,
          builder: () => const _ProxySettingView(),
        ).toSliver(),
        _PopupWindowSetting(
          title: "DNS Overrides".tl,
          builder: () => const _DNSOverrides(),
        ).toSliver(),
        _SettingPartTitle(
          title: "Download Concurrency (Network)".tl,
          icon: Icons.cloud_download_outlined,
        ),
        _SliderSetting(
          title: "Concurrent Images per Comic".tl,
          description:
              "Simultaneous image requests per comic chapter (network concurrency, independent of CPU cores)."
                  .tl,
          settingsIndex: 'downloadThreads',
          interval: 1,
          min: 1,
          max: 16,
        ).toSliver(),
        _SliderSetting(
          title: "Max Concurrent Comics".tl,
          description:
              "How many comics download at once in the queue (tasks from the same source stay serialized)."
                  .tl,
          settingsIndex: 'maxConcurrentDownloads',
          interval: 1,
          min: 1,
          max: 6,
          onChanged: () => LocalManager().scheduleDownloads(),
        ).toSliver(),
        _SliderSetting(
          title: "Chapter Prefetch Window".tl,
          description:
              "How many upcoming chapters load image lists ahead while downloading the current chapter."
                  .tl,
          settingsIndex: 'chapterPrefetchWindow',
          interval: 1,
          min: 1,
          max: 2,
        ).toSliver(),
        _SwitchSetting(
          title: "Auto resume downloads on startup".tl,
          subtitle:
              "Automatically resume unfinished downloads after restarting the app."
                  .tl,
          settingKey: 'autoResumeDownloadsOnStartup',
        ).toSliver(),
        if (App.isAndroid) ...[
          _SettingPartTitle(
            title: "External Storage (SAF) Writing".tl,
            icon: Icons.sd_storage_outlined,
          ),
          SelectSetting(
            title: "External Storage (SAF) Download Mode".tl,
            settingKey: 'safDownloadMode',
            optionTranslation: {
              'direct': 'Direct Write (Default)'.tl,
              'staging': 'Cache First, Batch Copy (Faster)'.tl,
            },
            help:
                "Direct Write saves pages straight to the external folder. Cache First writes to app cache and copies in batches, which is faster on Android SAF."
                    .tl,
            beforeChange: (value) =>
                confirmSafDownloadModeChange(context, value),
            onChanged: () {
              if (!mounted) return;
              setState(() {});
              context.showMessage(message: "Download mode switched".tl);
            },
          ).toSliver(),
          _SliderSetting(
            title: "SAF Direct Write Concurrency".tl,
            description:
                "Used in Direct Write mode: native SAF writer workers (device has @cores CPU cores, default @half)."
                    .tlParams({
                      'cores': Platform.numberOfProcessors,
                      'half': Settings.defaultHalfCpuThreads,
                    }),
            settingsIndex: 'safDirectWriteThreads',
            interval: 1,
            min: 1,
            max: 8,
          ).toSliver(),
          _SliderSetting(
            title: "SAF Batch Copy Workers".tl,
            description:
                "Used in Cache First mode: background workers copying cached batches to SAF (device has @cores CPU cores, default @half)."
                    .tlParams({
                      'cores': Platform.numberOfProcessors,
                      'half': Settings.defaultHalfCpuThreads,
                    }),
            settingsIndex: 'safCopyThreads',
            interval: 1,
            min: 1,
            max: 8,
          ).toSliver(),
        ],
      ],
    );
  }
}

class _ProxySettingView extends StatefulWidget {
  const _ProxySettingView();

  @override
  State<_ProxySettingView> createState() => _ProxySettingViewState();
}

class _ProxySettingViewState extends State<_ProxySettingView> {
  String type = '';
  String host = '';
  String port = '';
  String username = '';
  String password = '';

  // USERNAME:PASSWORD@HOST:PORT
  String toProxyStr() {
    if (type == 'direct') {
      return 'direct';
    } else if (type == 'system') {
      return 'system';
    }
    var res = '';
    if (username.isNotEmpty) {
      res += username;
      if (password.isNotEmpty) {
        res += ':$password';
      }
      res += '@';
    }
    res += host;
    if (port.isNotEmpty) {
      res += ':$port';
    }
    return res;
  }

  void parseProxyString(String proxy) {
    if (proxy == 'direct') {
      type = 'direct';
      return;
    } else if (proxy == 'system') {
      type = 'system';
      return;
    }
    type = 'manual';
    var parts = proxy.split('@');
    if (parts.length == 2) {
      var auth = parts[0].split(':');
      if (auth.length == 2) {
        username = auth[0];
        password = auth[1];
      }
      parts = parts[1].split(':');
      if (parts.length == 2) {
        host = parts[0];
        port = parts[1];
      }
    } else {
      parts = proxy.split(':');
      if (parts.length == 2) {
        host = parts[0];
        port = parts[1];
      }
    }
  }

  @override
  void initState() {
    var proxy = appdata.settings['proxy'];
    parseProxyString(proxy);
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return PopUpWidgetScaffold(
      title: "Proxy".tl,
      body: SingleChildScrollView(
        child: RadioGroup<String>(
          groupValue: type,
          onChanged: (v) {
            setState(() {
              type = v ?? type;
            });
            if (type != 'manual') {
              appdata.settings['proxy'] = toProxyStr();
              appdata.saveData();
            }
          },
          child: Column(
            children: [
              RadioListTile<String>(
                title: Text("Direct".tl),
                value: 'direct',
              ),
              RadioListTile<String>(
                title: Text("System".tl),
                value: 'system',
              ),
              RadioListTile(
                title: Text("Manual".tl),
                value: 'manual',
              ),
              if (type == 'manual') buildManualProxy(),
            ],
          ),
        ),
      ),
    );
  }

  var formKey = GlobalKey<FormState>();

  Widget buildManualProxy() {
    return Form(
      key: formKey,
      child: Column(
        children: [
          TextFormField(
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: "Host".tl,
            ),
            controller: TextEditingController(text: host),
            onChanged: (v) {
              host = v;
            },
            validator: (v) {
              if (v?.isEmpty ?? false) {
                return "Host cannot be empty".tl;
              }
              return null;
            },
          ),
          const SizedBox(height: 8),
          TextFormField(
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: "Port".tl,
            ),
            controller: TextEditingController(text: port),
            onChanged: (v) {
              port = v;
            },
            validator: (v) {
              if (v?.isEmpty ?? true) {
                return null;
              }
              if (int.tryParse(v!) == null) {
                return "Port must be a number".tl;
              }
              return null;
            },
          ),
          const SizedBox(height: 8),
          TextFormField(
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: "Username".tl,
            ),
            controller: TextEditingController(text: username),
            onChanged: (v) {
              username = v;
            },
            validator: (v) {
              if ((v?.isEmpty ?? false) && password.isNotEmpty) {
                return "Username cannot be empty".tl;
              }
              return null;
            },
          ),
          const SizedBox(height: 8),
          TextFormField(
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: "Password".tl,
            ),
            controller: TextEditingController(text: password),
            onChanged: (v) {
              password = v;
            },
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                appdata.settings['proxy'] = toProxyStr();
                appdata.saveData();
                App.rootContext.pop();
              }
            },
            child: Text("Save".tl),
          ),
        ],
      ),
    ).paddingHorizontal(16).paddingTop(16);
  }
}

class _DNSOverrides extends StatefulWidget {
  const _DNSOverrides();

  @override
  State<_DNSOverrides> createState() => __DNSOverridesState();
}

class __DNSOverridesState extends State<_DNSOverrides> {
  var overrides = <(TextEditingController, TextEditingController)>[];

  @override
  void initState() {
    for (var entry in (appdata.settings['dnsOverrides'] as Map).entries) {
      if (entry.key is String && entry.value is String) {
        overrides.add((
          TextEditingController(text: entry.key),
          TextEditingController(text: entry.value)
        ));
      }
    }
    super.initState();
  }

  @override
  void dispose() {
    var map = <String, String>{};
    for (var entry in overrides) {
      map[entry.$1.text] = entry.$2.text;
    }
    appdata.settings['dnsOverrides'] = map;
    appdata.saveData();
    JsEngine().resetDio();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopUpWidgetScaffold(
      title: "DNS Overrides".tl,
      body: SingleChildScrollView(
        child: Column(
          children: [
            _SwitchSetting(
              title: "Enable DNS Overrides".tl,
              settingKey: "enableDnsOverrides",
            ),
            _SwitchSetting(
              title: "Server Name Indication",
              settingKey: "sni",
            ),
            const SizedBox(height: 8),
            Container(
              height: 1,
              margin: EdgeInsets.symmetric(horizontal: 8),
              color: context.colorScheme.outlineVariant,
            ),
            for (var i = 0; i < overrides.length; i++) buildOverride(i),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () {
                setState(() {
                  overrides
                      .add((TextEditingController(), TextEditingController()));
                });
              },
              icon: const Icon(Icons.add),
              label: Text("Add".tl),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildOverride(int index) {
    var entry = overrides[index];
    return Container(
      key: ValueKey(index),
      height: 48,
      margin: EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: context.colorScheme.outlineVariant,
          ),
          left: BorderSide(
            color: context.colorScheme.outlineVariant,
          ),
          right: BorderSide(
            color: context.colorScheme.outlineVariant,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              decoration: InputDecoration(
                border: InputBorder.none,
                hintText: "Domain".tl,
              ),
              controller: entry.$1,
            ).paddingHorizontal(8),
          ),
          Container(
            width: 1,
            color: context.colorScheme.outlineVariant,
          ),
          Expanded(
            child: TextField(
              decoration: InputDecoration(
                border: InputBorder.none,
                hintText: "IP".tl,
              ),
              controller: entry.$2,
            ).paddingHorizontal(8),
          ),
          Container(
            width: 1,
            color: context.colorScheme.outlineVariant,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              setState(() {
                overrides.removeAt(index);
              });
            },
          ),
        ],
      ),
    );
  }
}
