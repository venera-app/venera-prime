import 'dart:async';
import "package:flutter/material.dart";
import "package:venera/foundation/search_history.dart";
import "package:venera/utils/search_options.dart";
import 'package:shimmer_animation/shimmer_animation.dart';
import "package:venera/components/components.dart";
import "package:venera/foundation/app.dart";
import "package:venera/foundation/appdata.dart";
import "package:venera/foundation/comic_source/comic_source.dart";
import "package:venera/foundation/log.dart";
import "package:venera/init.dart";
import "package:venera/pages/search_result_page.dart";
import "package:venera/utils/translations.dart";

List<String> aggregateSelection(Iterable<String> enabled, Object? saved) {
  final selected = saved is List ? saved.whereType<String>().toSet() : null;
  return enabled
      .where((key) => selected == null || selected.contains(key))
      .toList();
}

class AggregatedSearchPage extends StatefulWidget {
  const AggregatedSearchPage({super.key, required this.keyword});

  final String keyword;

  @override
  State<AggregatedSearchPage> createState() => _AggregatedSearchPageState();
}

class _AggregatedSearchPageState extends State<AggregatedSearchPage> {
  List<ComicSource> sources = [];

  late final SearchBarController controller;

  var _keyword = "";

  void _resolveSources() {
    var all = ComicSource.all()
        .where((e) => e.searchPageData != null)
        .map((e) => e.key)
        .toList();
    var settings = appdata.settings['searchSources'] as List;
    var enabled = <String>[];
    for (var source in settings) {
      if (all.contains(source)) {
        enabled.add(source);
      }
    }
    final keys = aggregateSelection(
      enabled,
      appdata.settings['chooseAggregateSources'] == true
          ? appdata.settings['aggregateSources']
          : null,
    );
    sources = keys
        .map((e) => ComicSource.find(e))
        .whereType<ComicSource>()
        .toList();
  }

  void _onComicSourcesChanged() {
    if (!mounted) return;
    setState(() {
      _resolveSources();
    });
  }

  @override
  void initState() {
    _resolveSources();
    ComicSourceManager().addListener(_onComicSourcesChanged);
    _keyword = widget.keyword;
    appdata.rememberSearch(
      SearchHistoryEntry(keyword: _keyword, sourceKey: ''),
    );
    controller = SearchBarController(
      currentText: widget.keyword,
      onSearch: (text) {
        if (text.trim().isEmpty) return;
        setState(() {
          _keyword = text.trim();
          if (_keyword.isNotEmpty) {
            appdata.rememberSearch(
              SearchHistoryEntry(keyword: _keyword, sourceKey: ''),
            );
          }
        });
      },
    );
    super.initState();
  }

  @override
  void dispose() {
    ComicSourceManager().removeListener(_onComicSourcesChanged);
    unawaited(appdata.flushSearchProgress());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SmoothCustomScrollView(
      slivers: [
        SliverSearchBar(controller: controller),
        if (sources.isEmpty)
          SliverFillRemaining(
            child: ComicSourceManager().isInitializing
                ? const Center(child: CircularProgressIndicator())
                : ComicSourceManager().hasInitializationError
                ? NetworkError(
                    message: "${'Initialize comic sources'.tl}: ${'Failed'.tl}",
                    retry: () {
                      unawaited(
                        ensureComicSourcesInitialized().catchError((
                          Object error,
                          StackTrace stack,
                        ) {
                          Log.error('AggregatedSearch', error, stack);
                        }),
                      );
                    },
                    withAppbar: false,
                  )
                : Center(child: Text('Select at least one search source'.tl)),
          ),
        SliverList(
          key: ValueKey(_keyword),
          delegate: SliverChildBuilderDelegate((context, index) {
            final source = sources[index];
            return _SliverSearchResult(
              key: ValueKey(source.key),
              source: source,
              keyword: _keyword,
            );
          }, childCount: sources.length),
        ),
      ],
    );
  }
}

class _SliverSearchResult extends StatefulWidget {
  const _SliverSearchResult({
    required this.source,
    required this.keyword,
    super.key,
  });

  final ComicSource source;

  final String keyword;

  @override
  State<_SliverSearchResult> createState() => _SliverSearchResultState();
}

class _SliverSearchResultState extends State<_SliverSearchResult>
    with AutomaticKeepAliveClientMixin {
  bool isLoading = true;

  static const _kComicHeight = 162.0;

  get _comicWidth => _kComicHeight * 0.7;

  static const _kLeftPadding = 16.0;

  List<Comic>? comics;

  String? error;

  void load() async {
    final data = widget.source.searchPageData!;
    var options = defaultSearchOptions(data.searchOptions ?? []);
    if (data.loadPage != null) {
      var res = await data.loadPage!(widget.keyword, 1, options);
      if (!mounted) return;
      if (!res.error) {
        setState(() {
          comics = res.data;
          isLoading = false;
        });
      } else {
        setState(() {
          error = res.errorMessage ?? "Unknown error".tl;
          isLoading = false;
        });
      }
    } else if (data.loadNext != null) {
      var res = await data.loadNext!(widget.keyword, null, options);
      if (!mounted) return;
      if (!res.error) {
        setState(() {
          comics = res.data;
          isLoading = false;
        });
      } else {
        setState(() {
          error = res.errorMessage ?? "Unknown error".tl;
          isLoading = false;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Widget buildPlaceHolder() {
    return Container(
      height: _kComicHeight,
      width: _comicWidth,
      margin: const EdgeInsets.only(left: _kLeftPadding),
      decoration: BoxDecoration(
        color: context.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
      ),
    );
  }

  Widget buildComic(Comic c) {
    return SimpleComicTile(
      comic: c,
      withTitle: true,
    ).paddingLeft(_kLeftPadding).paddingBottom(2);
  }

  @override
  Widget build(BuildContext context) {
    if (error != null && error!.startsWith("CloudflareException")) {
      error = "Cloudflare verification required".tl;
    }
    super.build(context);
    return InkWell(
      onTap: () {
        context.to(
          () => SearchResultPage(
            text: widget.keyword,
            sourceKey: widget.source.key,
            options: defaultSearchOptions(
              widget.source.searchPageData!.searchOptions ?? [],
            ),
          ),
        );
      },
      child: Column(
        children: [
          ListTile(
            mouseCursor: SystemMouseCursors.click,
            title: Text(widget.source.name),
          ),
          if (isLoading)
            SizedBox(
              height: _kComicHeight,
              width: double.infinity,
              child: Shimmer(
                child: LayoutBuilder(
                  builder: (context, constrains) {
                    var itemWidth = _comicWidth + _kLeftPadding;
                    var items = (constrains.maxWidth / itemWidth).ceil();
                    return Stack(
                      children: [
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          child: Row(
                            children: List.generate(
                              items,
                              (index) => buildPlaceHolder(),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            )
          else if (error != null || comics == null || comics!.isEmpty)
            SizedBox(
              height: _kComicHeight,
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.error_outline),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          error ?? "No search results found".tl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                ],
              ).paddingHorizontal(16),
            )
          else
            SizedBox(
              height: _kComicHeight,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [for (var c in comics!) buildComic(c)],
              ),
            ),
        ],
      ).paddingBottom(16),
    );
  }

  @override
  bool get wantKeepAlive => true;
}
