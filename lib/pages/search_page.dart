import 'dart:async';
import 'package:venera/utils/search_options.dart';
import 'dart:convert';
import 'package:venera/foundation/search_history.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/global_state.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/init.dart';
import 'package:venera/pages/aggregated_search_page.dart';
import 'package:venera/pages/search_result_page.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/app_links.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/tags_translation.dart';
import 'package:venera/utils/translations.dart';

import 'comic_details_page/comic_page.dart';
import 'comic_source_page.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  static const _kSearchTargetHeaderHeight = 56.0;
  static const _kSearchChipRowHeight = 40.0;
  static const _kAggregatedToggleHeight = 56.0;
  static const _kPlaceholderTargetHeight =
      _kSearchTargetHeaderHeight +
      _kSearchChipRowHeight +
      _kAggregatedToggleHeight;
  static const _kEmptyTargetHeight = 280.0;

  late final SearchBarController controller;

  late List<String> searchSources;

  String searchTarget = "";

  bool _userSelectedTarget = false;

  bool _animateSearchOptions = false;

  SearchPageData? get currentSearchPageData =>
      ComicSource.find(searchTarget)?.searchPageData;

  bool aggregatedSearch = false;
  bool get subset => appdata.settings['chooseAggregateSources'] == true;
  List<String> get chosen =>
      aggregateSelection(searchSources, appdata.settings['aggregateSources']);

  void saveSelection(List<String> keys) {
    appdata.settings['aggregateSources'] = keys;
    appdata.saveData();
    update();
  }

  bool canAggregate() {
    if (!subset || chosen.isNotEmpty) return true;
    context.showMessage(
      message: 'Select at least one search source'.tl,
      bottomPadding: 48,
    );
    return false;
  }

  var focusNode = FocusNode();

  var options = <String>[];

  void update() {
    if (mounted) setState(() {});
  }

  Future<void> _tryEnsureComicSourcesInitialized() async {
    try {
      await ensureComicSourcesInitialized();
    } catch (error, stack) {
      Log.error('Search', error, stack);
    }
  }

  Future<void> search([String? text]) async {
    final keyword = (text ?? controller.text).trim();
    if (keyword.isEmpty) {
      return;
    }
    if (aggregatedSearch) {
      if (!(searchSources.isEmpty && !ComicSourceManager().isReady) &&
          !canAggregate()) {
        return;
      }
      await context.to(() => AggregatedSearchPage(keyword: keyword));
      if (mounted) update();
    } else {
      if (searchTarget.isEmpty && !ComicSourceManager().isReady) {
        await _tryEnsureComicSourcesInitialized();
        if (!mounted) return;
        findSearchSources();
      }
      if (searchTarget.isEmpty) {
        return;
      }
      await context.to(
        () => SearchResultPage(
          text: keyword,
          sourceKey: searchTarget,
          options: options,
        ),
      );
      if (mounted) update();
    }
  }

  Future<void> openHistory(SearchHistoryEntry entry) async {
    if (entry.isLegacy) {
      if (searchSources.isEmpty && !ComicSourceManager().isReady) {
        await _tryEnsureComicSourcesInitialized();
        if (!mounted) return;
        findSearchSources();
      }
      if (searchSources.isEmpty) return;
      await search(entry.keyword);
      return;
    }
    if (entry.isAggregate) {
      if (!(searchSources.isEmpty && !ComicSourceManager().isReady) &&
          !canAggregate()) {
        return;
      }
      await context.to(() => AggregatedSearchPage(keyword: entry.keyword));
    } else {
      var source = ComicSource.find(entry.sourceKey!);
      if (source == null && !ComicSourceManager().isReady) {
        await _tryEnsureComicSourcesInitialized();
        if (!mounted) return;
        findSearchSources();
        source = ComicSource.find(entry.sourceKey!);
      }
      if (source?.searchPageData == null) {
        final replacement = await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text(
              'This search source is unavailable. Choose another source.'.tl,
            ),
            children: [
              for (final key in searchSources)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, key),
                  child: Text(ComicSource.find(key)?.name ?? key),
                ),
            ],
          ),
        );
        if (!mounted || replacement == null) return;
        await context.to(
          () => SearchResultPage(text: entry.keyword, sourceKey: replacement),
        );
      } else {
        await context.to(
          () => SearchResultPage(
            text: entry.keyword,
            sourceKey: entry.sourceKey!,
            options: entry.options,
            historyEntry: entry,
          ),
        );
      }
    }
    if (mounted) update();
  }

  var suggestions = <Pair<String, TranslationType>>[];

  bool canHandleUrl(String text) {
    if (!text.isURL) return false;
    for (var source in ComicSource.all()) {
      if (source.linkHandler != null) {
        var uri = Uri.parse(text);
        if (source.linkHandler!.domains.contains(uri.host)) {
          return true;
        }
      }
    }
    return false;
  }

  void findSuggestions() {
    var text = controller.text.split(" ").last;
    var suggestions = this.suggestions;

    suggestions.clear();

    if (canHandleUrl(controller.text)) {
      suggestions.add(Pair("**URL**", TranslationType.other));
    } else {
      var text = controller.text;

      for (var comicSource in ComicSource.all()) {
        if (comicSource.idMatcher?.hasMatch(text) ?? false) {
          suggestions.add(
            Pair("**${comicSource.key}**", TranslationType.other),
          );
        }
      }
    }

    if (!(ComicSource.find(searchTarget)?.enableTagsSuggestions ?? false)) {
      update();
      return;
    }

    bool check(String text, String key, String value) {
      if (text.removeAllBlank == "") {
        return false;
      }
      if (key.length >= text.length && key.substring(0, text.length) == text ||
          (key.contains(" ") &&
              key.split(" ").last.length >= text.length &&
              key.split(" ").last.substring(0, text.length) == text)) {
        return true;
      } else if (value.length >= text.length && value.contains(text)) {
        return true;
      }
      return false;
    }

    void find(Map<String, String> map, TranslationType type) {
      for (var element in map.entries) {
        if (suggestions.length > 100) {
          break;
        }
        if (check(text, element.key, element.value)) {
          suggestions.add(Pair(element.key, type));
        }
      }
    }

    find(TagsTranslation.femaleTags, TranslationType.female);
    find(TagsTranslation.maleTags, TranslationType.male);
    find(TagsTranslation.parodyTags, TranslationType.parody);
    find(TagsTranslation.characterTranslations, TranslationType.character);
    find(TagsTranslation.otherTags, TranslationType.other);
    find(TagsTranslation.mixedTags, TranslationType.mixed);
    find(TagsTranslation.languageTranslations, TranslationType.language);
    find(TagsTranslation.artistTags, TranslationType.artist);
    find(TagsTranslation.groupTags, TranslationType.group);
    find(TagsTranslation.cosplayerTags, TranslationType.cosplayer);
    update();
  }

  @override
  void initState() {
    var defaultSearchTarget = appdata.settings['defaultSearchTarget'];
    if (defaultSearchTarget == "_aggregated_") {
      aggregatedSearch = true;
    }
    findSearchSources();
    controller = SearchBarController(onSearch: search);
    appdata.settings.addListener(updateSearchSourcesIfNeeded);
    ComicSourceManager().addListener(updateSearchSourcesIfNeeded);
    super.initState();
  }

  @override
  void dispose() {
    focusNode.dispose();
    appdata.settings.removeListener(updateSearchSourcesIfNeeded);
    ComicSourceManager().removeListener(updateSearchSourcesIfNeeded);
    super.dispose();
  }

  void findSearchSources() {
    var all = ComicSource.all()
        .where((e) => e.searchPageData != null)
        .map((e) => e.key)
        .toList();
    var settings = appdata.settings['searchSources'] as List;
    var sources = <String>[];
    for (var source in settings) {
      if (all.contains(source)) {
        sources.add(source);
      }
    }
    searchSources = sources;
    final defaultSearchTarget = appdata.settings['defaultSearchTarget'];
    if (!_userSelectedTarget &&
        defaultSearchTarget is String &&
        defaultSearchTarget != "_aggregated_" &&
        searchSources.contains(defaultSearchTarget)) {
      searchTarget = defaultSearchTarget;
    } else if (!searchSources.contains(searchTarget)) {
      searchTarget = searchSources.firstOrNull ?? "";
    }
  }

  void updateSearchSourcesIfNeeded() {
    if (!mounted) return;
    var old = searchSources;
    findSearchSources();
    if (old.isEqualTo(searchSources) &&
        !aggregatedSearch &&
        searchSources.isNotEmpty) {
      return;
    }
    setState(() {});
  }

  void manageSearchSources() {
    showPopUpWidget(App.rootContext, setSearchSourcesWidget());
  }

  Widget buildEmpty() {
    var msg = "No Search Sources".tl;
    msg += '\n';
    VoidCallback onTap;
    if (ComicSource.isEmpty) {
      msg += "Please add some sources".tl;
      onTap = () {
        context.to(() => ComicSourcePage());
      };
    } else {
      msg += "Please check your settings".tl;
      onTap = manageSearchSources;
    }
    return NetworkError(
      message: msg,
      retry: onTap,
      withAppbar: true,
      buttonText: "Manage".tl,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (searchSources.isEmpty &&
        !ComicSourceManager().isInitializing &&
        !ComicSourceManager().hasInitializationError) {
      return Scaffold(
        body: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: SizedBox(
                height: _kEmptyTargetHeight,
                child: buildEmpty(),
              ),
            ),
            _SearchHistory(openHistory, key: const ValueKey('search-history')),
          ],
        ),
      );
    }
    return Scaffold(
      body: SmoothCustomScrollView(slivers: buildSlivers().toList()),
    );
  }

  Iterable<Widget> buildSlivers() sync* {
    yield SliverSearchBar(
      controller: controller,
      onChanged: (s) {
        findSuggestions();
      },
      focusNode: focusNode,
    );
    if (suggestions.isNotEmpty) {
      yield buildSuggestions(context);
    } else {
      if (searchSources.isEmpty) {
        if (ComicSourceManager().isInitializing) {
          final configuredCount =
              (appdata.settings['searchSources'] as List).length;
          // Exact chip wrapping and searchOptions heights depend on loaded
          // source metadata; reserve one standard target block when sources
          // are configured, or match buildEmpty() total height (accounting for
          // the pinned SliverSearchBar above) when none are.
          final emptyPlaceholderHeight =
              (_kEmptyTargetHeight -
                      SliverSearchBar.appBarHeight -
                      MediaQuery.of(context).padding.top)
                  .clamp(0.0, double.infinity);
          yield SliverToBoxAdapter(
            child: SizedBox(
              height: configuredCount > 0
                  ? _kPlaceholderTargetHeight
                  : emptyPlaceholderHeight,
              child: const DelayedProgressIndicator(),
            ),
          );
        } else {
          yield SliverToBoxAdapter(
            child: SizedBox(
              height: 220,
              child: NetworkError(
                message: "${'Initialize comic sources'.tl}: ${'Failed'.tl}",
                retry: () {
                  unawaited(
                    ensureComicSourcesInitialized().catchError((
                      Object error,
                      StackTrace stack,
                    ) {
                      Log.error('Search', error, stack);
                    }),
                  );
                },
                withAppbar: false,
              ),
            ),
          );
        }
      } else {
        yield buildSearchTarget();
        final optionsSliver = buildSearchOptions();
        yield _animateSearchOptions
            ? SliverAnimatedPaintExtent(
                duration: const Duration(milliseconds: 200),
                child: optionsSliver,
              )
            : optionsSliver;
      }
      yield _SearchHistory(openHistory, key: const ValueKey('search-history'));
    }
  }

  Widget buildSearchTarget() {
    final active = chosen.toSet();
    var sources = searchSources
        .map((e) => ComicSource.find(e))
        .whereType<ComicSource>()
        .toList();
    return SliverToBoxAdapter(
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.search),
              title: Text("Search in".tl),
              trailing: IconButton(
                icon: const Icon(Icons.settings),
                onPressed: manageSearchSources,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: sources.map((e) {
                return OptionChip(
                  text: e.name,
                  isSelected: aggregatedSearch
                      ? !subset || active.contains(e.key)
                      : searchTarget == e.key,
                  onTap: () {
                    if (aggregatedSearch) {
                      if (subset) {
                        final next = chosen;
                        if (!next.remove(e.key)) next.add(e.key);
                        saveSelection(next);
                      }
                      return;
                    }
                    setState(() {
                      _userSelectedTarget = true;
                      _animateSearchOptions = true;
                      searchTarget = e.key;
                      useDefaultOptions();
                    });
                  },
                );
              }).toList(),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text("Aggregated Search".tl),
              trailing: aggregatedSearch && subset
                  ? TextButton(
                      onPressed: () => saveSelection(
                        active.length == sources.length
                            ? []
                            : [...searchSources],
                      ),
                      child: Text(
                        active.length == sources.length
                            ? 'Deselect'.tl
                            : 'Select All'.tl,
                      ),
                    )
                  : null,
              leading: Checkbox(
                value: aggregatedSearch,
                onChanged: (value) {
                  setState(() {
                    _animateSearchOptions = true;
                    aggregatedSearch = value ?? false;
                  });
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void useDefaultOptions() {
    final searchOptions = currentSearchPageData?.searchOptions ?? [];
    options = defaultSearchOptions(searchOptions);
  }

  Widget buildSearchOptions() {
    if (aggregatedSearch) {
      return const SliverToBoxAdapter(child: SizedBox());
    }

    var children = <Widget>[];

    final searchOptions = currentSearchPageData?.searchOptions ?? [];
    if (searchOptions.length != options.length) {
      useDefaultOptions();
    }
    if (searchOptions.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox());
    }
    for (int i = 0; i < searchOptions.length; i++) {
      final option = searchOptions[i];
      children.add(
        SearchOptionWidget(
          option: option,
          value: options[i],
          onChanged: (value) {
            options[i] = value;
            update();
          },
          sourceKey: searchTarget,
        ),
      );
    }

    return SliverToBoxAdapter(
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }

  Widget buildSuggestions(BuildContext context) {
    bool check(String text, String key, String value) {
      if (text.removeAllBlank == "") {
        return false;
      }
      if (key.length >= text.length && key.substring(0, text.length) == text ||
          (key.contains(" ") &&
              key.split(" ").last.length >= text.length &&
              key.split(" ").last.substring(0, text.length) == text)) {
        return true;
      } else if (value.length >= text.length && value.contains(text)) {
        return true;
      }
      return false;
    }

    void onSelected(String text, TranslationType? type) {
      var words = controller.text.split(" ");
      if (words.length >= 2 &&
          check(
            "${words[words.length - 2]} ${words[words.length - 1]}",
            text,
            text.translateTagsToCN,
          )) {
        controller.text = controller.text.replaceLast(
          "${words[words.length - 2]} ${words[words.length - 1]}",
          "",
        );
      } else {
        controller.text = controller.text.replaceLast(
          words[words.length - 1],
          "",
        );
      }
      final source = ComicSource.find(searchTarget);
      String insert;
      if (source?.onTagSuggestionSelected != null) {
        insert = source!.onTagSuggestionSelected!(type?.name ?? '', text);
      } else {
        var t = text;
        if (t.contains(' ')) t = "'$t'";
        insert = type != null ? "${type.name}:$t" : t;
      }
      controller.text += "$insert ";
      suggestions.clear();
      update();
      focusNode.requestFocus();
    }

    bool showMethod = MediaQuery.of(context).size.width < 600;
    bool showTranslation = App.locale.languageCode == "zh";
    Widget buildItem(Pair<String, TranslationType> value) {
      if (value.left == "**URL**") {
        return ListTile(
          leading: const Icon(Icons.link),
          title: Text("Open link".tl),
          subtitle: Text(
            controller.text,
            maxLines: 1,
            overflow: TextOverflow.fade,
          ),
          trailing: const Icon(Icons.arrow_right),
          onTap: () {
            setState(() {
              suggestions.clear();
            });
            handleAppLink(Uri.parse(controller.text));
          },
        );
      }

      if (RegExp(r"^\*\*.*\*\*$").hasMatch(value.left)) {
        var key = value.left.substring(2, value.left.length - 2);
        var comicSource = ComicSource.find(key);
        if (comicSource == null) {
          return const SizedBox();
        }
        return ListTile(
          leading: const Icon(Icons.link),
          title: Text("${"Open comic".tl}: ${comicSource.name}"),
          subtitle: Text(
            controller.text,
            maxLines: 1,
            overflow: TextOverflow.fade,
          ),
          trailing: const Icon(Icons.arrow_right),
          onTap: () {
            context.to(() => ComicPage(sourceKey: key, id: controller.text));
          },
        );
      }

      var subTitle = TagsTranslation.translationTagWithNamespace(
        value.left,
        value.right.name,
      );
      return ListTile(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Expanded(child: Text(value.left)),
            if (!showMethod) const SizedBox(width: 12),
            if (!showMethod && showTranslation)
              Text(
                subTitle,
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
          ],
        ),
        subtitle: (showMethod && showTranslation) ? Text(subTitle) : null,
        trailing: Text(value.right.name, style: const TextStyle(fontSize: 13)),
        onTap: () => onSelected(value.left, value.right),
      );
    }

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: ListTile(
            leading: const Icon(Icons.hub_outlined),
            title: Text("Suggestions".tl),
            trailing: Tooltip(
              message: "Clear".tl,
              child: IconButton(
                icon: const Icon(Icons.clear_all),
                onPressed: () {
                  suggestions.clear();
                  update();
                },
              ),
            ),
          ),
        ),
        SliverList(
          delegate: SliverChildBuilderDelegate((context, index) {
            return buildItem(suggestions[index]);
          }, childCount: suggestions.length),
        ),
      ],
    );
  }
}

class SearchOptionWidget extends StatelessWidget {
  const SearchOptionWidget({
    super.key,
    required this.option,
    required this.value,
    required this.onChanged,
    required this.sourceKey,
  });

  final SearchOptions option;

  final String value;

  final void Function(String) onChanged;

  final String sourceKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(option.label.ts(sourceKey)),
        ),
        if (option.type == 'select')
          Wrap(
            runSpacing: 8,
            spacing: 8,
            children: option.options.entries.map((e) {
              return OptionChip(
                text: e.value.ts(sourceKey),
                isSelected: value == e.key,
                onTap: () {
                  onChanged(e.key);
                },
              );
            }).toList(),
          ),
        if (option.type == 'multi-select')
          Wrap(
            runSpacing: 8,
            spacing: 8,
            children: option.options.entries.map((e) {
              return OptionChip(
                text: e.value.ts(sourceKey),
                isSelected: (jsonDecode(value) as List).contains(e.key),
                onTap: () {
                  var list = jsonDecode(value) as List;
                  if (list.contains(e.key)) {
                    list.remove(e.key);
                  } else {
                    list.add(e.key);
                  }
                  onChanged(jsonEncode(list));
                },
              );
            }).toList(),
          ),
        if (option.type == 'dropdown')
          Select(
            current: option.options[value],
            values: option.options.values.toList(),
            onTap: (index) {
              onChanged(option.options.keys.elementAt(index));
            },
            minWidth: 96,
          ),
      ],
    );
  }
}

class _SearchHistory extends StatefulWidget {
  const _SearchHistory(this.search, {super.key});

  final void Function(SearchHistoryEntry) search;

  @override
  State<_SearchHistory> createState() => _SearchHistoryState();
}

class _SearchHistoryState extends State<_SearchHistory> {
  bool get keywordOnly =>
      appdata.implicitData['keywordOnlySearchHistory'] == true;

  List<SearchHistoryEntry> get entries => keywordOnly
      ? appdata.searchHistory
            .map((word) => SearchHistoryEntry(keyword: word))
            .toList()
      : appdata.searchHistoryEntries;

  @override
  Widget build(BuildContext context) {
    final historyEntries = entries;
    return SliverList(
      delegate: SliverChildBuilderDelegate((context, index) {
        if (index == 0) {
          return const SizedBox(height: 16);
        }
        if (index == 1) {
          return ListTile(
            leading: const Icon(Icons.history),
            contentPadding: EdgeInsets.zero,
            title: Text("Search History".tl),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: keywordOnly
                      ? 'Switch to detailed search history'.tl
                      : 'Switch to keyword search history'.tl,
                  icon: Icon(keywordOnly ? Icons.manage_search : Icons.subject),
                  onPressed: () {
                    setState(() {
                      appdata.implicitData['keywordOnlySearchHistory'] =
                          !keywordOnly;
                    });
                    appdata.writeImplicitData();
                  },
                ),
                Flyout(
                  flyoutBuilder: (context) {
                    return FlyoutContent(
                      title: "Clear Search History".tl,
                      actions: [
                        FilledButton(
                          child: Text("Clear".tl),
                          onPressed: () {
                            appdata.clearSearchHistory();
                            context.pop();
                            setState(() {});
                          },
                        ),
                      ],
                    );
                  },
                  child: Builder(
                    builder: (context) {
                      return Tooltip(
                        message: "Clear".tl,
                        child: IconButton(
                          icon: const Icon(Icons.clear_all),
                          onPressed: () {
                            context
                                .findAncestorStateOfType<FlyoutState>()!
                                .show();
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        }
        return buildItem(historyEntries[index - 2]);
      }, childCount: 2 + historyEntries.length),
    ).sliverPaddingHorizontal(16);
  }

  Widget buildItem(SearchHistoryEntry entry) {
    final sourceName = entry.isAggregate
        ? 'Aggregated search'.tl
        : ComicSource.find(entry.sourceKey ?? '')?.name ?? entry.sourceName;
    void showMenu(Offset offset) {
      showMenuX(context, offset, [
        MenuEntry(
          icon: Icons.copy,
          text: 'Copy'.tl,
          onClick: () {
            Clipboard.setData(ClipboardData(text: entry.keyword));
          },
        ),
        MenuEntry(
          icon: Icons.delete,
          text: 'Delete'.tl,
          onClick: () {
            if (keywordOnly) {
              appdata.removeSearchHistory(entry.keyword);
            } else {
              appdata.removeSearchEntry(entry);
            }
            setState(() {});
          },
        ),
      ]);
    }

    return Builder(
      builder: (context) {
        return InkWell(
          onTap: () {
            widget.search(entry);
          },
          onLongPress: () {
            var renderBox = context.findRenderObject() as RenderBox;
            var offset = renderBox.localToGlobal(Offset.zero);
            showMenu(
              Offset(
                offset.dx + renderBox.size.width / 2 - 121,
                offset.dy + renderBox.size.height - 8,
              ),
            );
          },
          onSecondaryTapUp: (details) {
            showMenu(details.globalPosition);
          },
          child: Container(
            decoration: BoxDecoration(
              // color: context.colorScheme.surfaceContainer,
              border: Border(
                left: BorderSide(
                  color: context.colorScheme.outlineVariant,
                  width: 2,
                ),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(entry.keyword, style: ts.s14),
                    if (!entry.isLegacy)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          sourceName,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    if (entry.labels.isNotEmpty)
                      Text(
                        entry.labels.join(' · '),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (!entry.isLegacy && !entry.isAggregate)
                      Text(
                        'P${entry.page}',
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ).paddingBottom(8).paddingHorizontal(4);
      },
    );
  }
}
