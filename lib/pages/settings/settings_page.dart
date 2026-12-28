import 'dart:async';
import 'package:venera/foundation/chapter_trim.dart';
import 'package:venera/pages/project_notice.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/components/background_tasks.dart';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_reorderable_grid_view/widgets/reorderable_builder.dart';
import 'package:local_auth/local_auth.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/app_update.dart';
import 'package:venera/foundation/app_update_service.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/theme_colors.dart';
import 'package:venera/pages/settings/theme_color_dialog.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/download_debug_stats.dart';
import 'package:venera/foundation/favorite_settings.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/js_engine.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/pages/follow_updates_page.dart';
import 'package:venera/pages/reading_statistics_page.dart';
import 'package:venera/pages/settings/home_layout_page.dart';
import 'package:venera/pages/settings/cache_retention_setting.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/reader_orientation_behavior.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/utils/data.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/import_comic.dart';
import 'package:venera/utils/translations.dart';

export 'package:venera/foundation/app_update.dart' show LatestRelease;

part 'reader.dart';
part 'explore_settings.dart';
part 'setting_components.dart';
part 'settings_search.dart';
part 'appearance.dart';
part 'local_favorites.dart';
part 'app.dart';
part 'about.dart';
part 'app_update_dialog.dart';
part 'network.dart';
part 'debug.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({this.initialPage = -1, super.key});

  final int initialPage;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int currentPage = -1;

  final _searchController = TextEditingController();
  String _searchQuery = '';
  String _cachedSearchLocale = '';
  String _cachedSearchQuery = '';
  List<SettingsSearchResult> _cachedSearchResults = const [];
  Map<int, Set<String>> _cachedAliasMatchedTitles = const {};
  int _searchJumpToken = 0;
  SettingsSearchTarget? _searchTarget;

  String _currentSearchLocaleKey() {
    final locale = Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? '';
    final appLang = appdata.settings['language']?.toString() ?? '';
    return '$locale|$appLang';
  }

  void _ensureSearchCache() {
    final localeKey = _currentSearchLocaleKey();
    if (_cachedSearchLocale == localeKey &&
        _cachedSearchQuery == _searchQuery) {
      return;
    }
    _cachedSearchLocale = localeKey;
    _cachedSearchQuery = _searchQuery;
    if (_searchQuery.trim().isEmpty) {
      _cachedSearchResults = const [];
      _cachedAliasMatchedTitles = const {};
      return;
    }
    _cachedSearchResults = searchSettingsEntries(_searchQuery);
    _cachedAliasMatchedTitles = collectAliasMatchedTitles(
      _cachedSearchResults,
    );
  }

  void _scheduleTargetExpire(SettingsSearchTarget target, int remainingFrames) {
    if (target.isHandled) return;
    if (remainingFrames <= 0) {
      target.expire();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduleTargetExpire(target, remainingFrames - 1);
    });
  }

  ColorScheme get colors => Theme.of(context).colorScheme;

  bool get enableTwoViews => context.width > 720;

  final categories = <String>[
    "Explore",
    "Reading",
    "Appearance",
    "Local Favorites",
    "APP",
    "Network",
    "About",
    "Debug",
  ];

  final icons = <IconData>[
    Icons.explore,
    Icons.book,
    Icons.color_lens,
    Icons.collections_bookmark_rounded,
    Icons.apps,
    Icons.public,
    Icons.info,
    Icons.bug_report,
  ];

  @override
  void initState() {
    currentPage = widget.initialPage;
    super.initState();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(child: buildBody());
  }

  Widget buildBody() {
    _ensureSearchCache();
    if (enableTwoViews) {
      return Row(
        children: [
          SizedBox(width: 340, height: double.infinity, child: buildLeft()),
          Container(
            height: double.infinity,
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: context.colorScheme.outlineVariant,
                  width: 0.6,
                ),
              ),
            ),
          ),
          Expanded(
            child: SettingsSearchScope(
              query: _searchQuery,
              target: _searchTarget,
              aliasMatchedTitles: _cachedAliasMatchedTitles,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                transitionBuilder: (child, animation) {
                  return LayoutBuilder(
                    builder: (context, constrains) {
                      return AnimatedBuilder(
                        animation: animation,
                        builder: (context, _) {
                          var width = constrains.maxWidth;
                          var value = animation.isForwardOrCompleted
                              ? 1 - animation.value
                              : 1;
                          var left = width * value;
                          return Stack(
                            children: [
                              Positioned(
                                top: 0,
                                bottom: 0,
                                left: left,
                                width: width,
                                child: child,
                              ),
                            ],
                          );
                        },
                      );
                    },
                  );
                },
                child: buildRight(),
              ),
            ),
          ),
        ],
      );
    } else {
      return buildLeft();
    }
  }

  Widget buildLeft() {
    final hasQuery = _searchQuery.trim().isNotEmpty;
    return Material(
      child: Column(
        children: [
          SizedBox(height: MediaQuery.paddingOf(context).top),
          SizedBox(
            height: 56,
            child: Row(
              children: [
                const SizedBox(width: 4),
                Tooltip(
                  message: "Back".tl,
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: context.pop,
                  ),
                ),
                const SizedBox(width: 4),
                Text("Settings".tl, style: ts.s20),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: TextField(
                      key: const Key('settings-search-field'),
                      controller: _searchController,
                      onChanged: (value) {
                        setState(() {
                          _searchQuery = value;
                        });
                      },
                      textAlignVertical: TextAlignVertical.center,
                      style: ts.s14,
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: colors.surfaceContainerHighest.toOpacity(
                          0.55,
                        ),
                        hintText: "Search settings".tl,
                        hintStyle: ts.s12.copyWith(color: colors.outline),
                        prefixIcon: const Icon(Icons.search, size: 18),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 36,
                        ),
                        suffixIcon: _searchQuery.isEmpty
                            ? null
                            : IconButton(
                                key: const Key('settings-search-clear'),
                                tooltip: "Clear".tl,
                                padding: EdgeInsets.zero,
                                iconSize: 18,
                                icon: const Icon(Icons.close),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() {
                                    _searchQuery = '';
                                    _searchTarget = null;
                                  });
                                },
                              ),
                        suffixIconConstraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 36,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 8,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: hasQuery ? buildSearchResults() : buildCategories(),
          ),
        ],
      ),
    );
  }

  void _openCategory(
    int id, {
    String searchQuery = '',
    String? targetTitleKey,
  }) {
    final target = targetTitleKey == null
        ? null
        : SettingsSearchTarget(
            categoryIndex: id,
            titleKey: targetTitleKey,
            token: ++_searchJumpToken,
          );
    if (target != null) {
      _scheduleTargetExpire(target, 4);
    }
    if (enableTwoViews) {
      setState(() {
        currentPage = id;
        _searchTarget = target;
      });
    } else {
      FocusManager.instance.primaryFocus?.unfocus();
      context.to(
        () => _SettingsDetailPage(
          pageIndex: id,
          searchQuery: searchQuery,
          searchTarget: target,
          aliasMatchedTitles: _cachedAliasMatchedTitles,
        ),
      );
    }
  }

  Widget buildSearchResults() {
    final results = _cachedSearchResults;
    if (results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off, size: 40, color: colors.outline),
              const SizedBox(height: 8),
              Text(
                "No matching settings".tl,
                style: ts.s14.copyWith(color: colors.outline),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return ListView.builder(
      key: const Key('settings-search-results'),
      padding: EdgeInsets.zero,
      itemCount: results.length,
      itemBuilder: (context, index) {
        final result = results[index];
        final entry = result.entry;
        final subtitleText = entry.subtitleKey?.tl;
        final categoryLabel = entry.categoryKey.tl;
        return ListTile(
          dense: enableTwoViews,
          leading: Icon(icons[entry.categoryIndex], size: 20),
          title: HighlightedText(
            text: entry.titleKey.tl,
            matchedIndices: result.titleMatches,
            highlightAll: result.isAliasOnlyMatch,
            style: ts.s14,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (subtitleText != null)
                HighlightedText(
                  text: subtitleText,
                  matchedIndices: result.subtitleMatches,
                  style: ts.s12.copyWith(color: colors.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              Wrap(
                spacing: 6,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  HighlightedText(
                    text: categoryLabel,
                    matchedIndices: result.categoryMatches,
                    style: ts.s12.copyWith(color: colors.primary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (result.matchedAlias != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHighest.toOpacity(0.6),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: HighlightedText(
                        text: result.matchedAlias!,
                        matchedIndices: result.aliasMatches,
                        style: ts.s12.copyWith(
                          fontSize: 11,
                          color: colors.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ],
          ),
          onTap: () => _openCategory(
            entry.categoryIndex,
            searchQuery: _searchQuery,
            targetTitleKey: entry.titleKey,
          ),
        );
      },
    );
  }

  Widget buildCategories() {
    Widget buildItem(String name, int id) {
      final bool selected = id == currentPage;

      Widget content = AnimatedContainer(
        key: ValueKey(id),
        duration: const Duration(milliseconds: 200),
        width: double.infinity,
        height: 46,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
        decoration: BoxDecoration(
          color: selected ? colors.primaryContainer.toOpacity(0.36) : null,
          border: Border(
            left: BorderSide(
              color: selected ? colors.primary : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Row(
          children: [
            Icon(icons[id]),
            const SizedBox(width: 16),
            Text(name, style: ts.s16),
            const Spacer(),
            if (selected) const Icon(Icons.arrow_right),
          ],
        ),
      );

      return Padding(
        padding: enableTwoViews
            ? const EdgeInsets.fromLTRB(8, 0, 8, 0)
            : EdgeInsets.zero,
        child: InkWell(
          onTap: () => _openCategory(id),
          child: content,
        ).paddingVertical(4),
      );
    }

    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: categories.length,
      itemBuilder: (context, index) => buildItem(categories[index].tl, index),
    );
  }

  Widget buildRight() {
    if (currentPage == -1) {
      return const SizedBox(key: ValueKey(-1));
    }
    return Navigator(
      key: ValueKey(currentPage),
      onGenerateRoute: (settings) {
        return PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) {
            return _buildSettingsContent(currentPage);
          },
          transitionDuration: Duration.zero,
        );
      },
    );
  }

  Widget _buildSettingsContent(int pageIndex) {
    final page = switch (pageIndex) {
      0 => const ExploreSettings(),
      1 => const ReaderSettings(),
      2 => const AppearanceSettings(),
      3 => const LocalFavoritesSettings(),
      4 => const AppSettings(),
      5 => const NetworkSettings(),
      6 => const AboutSettings(),
      7 => const DebugPage(),
      _ => throw UnimplementedError(),
    };
    return _SettingsCategoryScope(categoryIndex: pageIndex, child: page);
  }
}

class _SettingsDetailPage extends StatelessWidget {
  const _SettingsDetailPage({
    required this.pageIndex,
    this.searchQuery = '',
    this.searchTarget,
    this.aliasMatchedTitles = const {},
  });

  final int pageIndex;
  final String searchQuery;
  final SettingsSearchTarget? searchTarget;
  final Map<int, Set<String>> aliasMatchedTitles;

  @override
  Widget build(BuildContext context) {
    return Material(
      child: SettingsSearchScope(
        query: searchQuery,
        target: searchTarget,
        aliasMatchedTitles: aliasMatchedTitles,
        child: _SettingsCategoryScope(
          categoryIndex: pageIndex,
          child: _buildPage(),
        ),
      ),
    );
  }

  Widget _buildPage() {
    return switch (pageIndex) {
      0 => const ExploreSettings(),
      1 => const ReaderSettings(),
      2 => const AppearanceSettings(),
      3 => const LocalFavoritesSettings(),
      4 => const AppSettings(),
      5 => const NetworkSettings(),
      6 => const AboutSettings(),
      7 => const DebugPage(),
      _ => throw UnimplementedError(),
    };
  }
}
