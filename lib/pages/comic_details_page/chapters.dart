part of 'comic_page.dart';

class _ComicChapters extends StatelessWidget {
  const _ComicChapters({
    this.history,
    required this.groupedMode,
    this.followUpdateInfo,
  });

  final History? history;

  final bool groupedMode;

  final FavoriteItemWithUpdateInfo? followUpdateInfo;

  @override
  Widget build(BuildContext context) {
    return groupedMode
        ? _GroupedComicChapters(history, followUpdateInfo: followUpdateInfo)
        : _NormalComicChapters(history, followUpdateInfo: followUpdateInfo);
  }
}

bool _shouldShowNewChapterBadge({
  required String chapterId,
  required String? latestChapterId,
  required bool visited,
  required FavoriteItemWithUpdateInfo? followUpdateInfo,
}) {
  if (visited) return false;
  switch (FavoriteSettings.newChapterBadgeMode) {
    case NewChapterBadgeMode.off:
      return false;
    case NewChapterBadgeMode.followOnly:
      if (followUpdateInfo == null || !followUpdateInfo.hasNewUpdate) {
        return false;
      }
      if (followUpdateInfo.newChapterIds.isNotEmpty) {
        return followUpdateInfo.newChapterIds.contains(chapterId);
      }
      return latestChapterId != null && chapterId == latestChapterId;
    case NewChapterBadgeMode.all:
      if (followUpdateInfo != null &&
          followUpdateInfo.hasNewUpdate &&
          followUpdateInfo.newChapterIds.contains(chapterId)) {
        return true;
      }
      return latestChapterId != null && chapterId == latestChapterId;
  }
}

class _ChapterCardWithBadge extends StatelessWidget {
  const _ChapterCardWithBadge({
    required this.title,
    required this.visited,
    required this.showNewBadge,
    required this.backgroundColor,
    required this.borderRadius,
    required this.onTap,
  });

  final String title;
  final bool visited;
  final bool showNewBadge;
  final Color backgroundColor;
  final double borderRadius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final card = Material(
      color: backgroundColor,
      borderRadius: BorderRadius.circular(borderRadius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(borderRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Center(
            child: Text(
              title.displayText,
              maxLines: 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: visited ? context.colorScheme.outline : null,
              ),
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
      child: showNewBadge
          ? Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(child: card),
                const Positioned(
                  top: -4,
                  right: -4,
                  child: _NewChapterBadge(),
                ),
              ],
            )
          : card,
    );
  }
}

class _NewChapterBadge extends StatelessWidget {
  const _NewChapterBadge();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        key: const Key('chapter-new-badge'),
        width: 24,
        height: 24,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: Colors.red,
          shape: BoxShape.circle,
          border: Border.all(
            color: context.colorScheme.surface,
            width: 1.5,
          ),
        ),
        alignment: Alignment.center,
        child: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            'NEW!',
            style: TextStyle(
              color: Colors.white,
              fontSize: 8,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              height: 1.0,
            ),
          ),
        ),
      ),
    );
  }
}

class _NormalComicChapters extends StatefulWidget {
  const _NormalComicChapters(this.history, {this.followUpdateInfo});

  final History? history;

  final FavoriteItemWithUpdateInfo? followUpdateInfo;

  @override
  State<_NormalComicChapters> createState() => _NormalComicChaptersState();
}

class _NormalComicChaptersState extends State<_NormalComicChapters> {
  late _ComicPageState state;

  bool showAll = false;

  late History? history;

  late ComicChapters chapters;

  @override
  void initState() {
    super.initState();
    history = widget.history;
  }

  @override
  void didChangeDependencies() {
    state = context.findAncestorStateOfType<_ComicPageState>()!;
    chapters = state.comic.chapters!;
    super.didChangeDependencies();
  }

  @override
  void didUpdateWidget(covariant _NormalComicChapters oldWidget) {
    super.didUpdateWidget(oldWidget);
    setState(() {
      history = widget.history;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constrains) {
        final visible =
            ChapterOrder.forComic(
              state.widget.id,
              state.widget.sourceKey,
            ).apply(
              ChapterVisibility.flat(
                chapters,
                hideDuplicates:
                    appdata.settings['hideDuplicateChapters'] == true,
              ),
              chapters.titles,
            );
        int length = visible.length;
        bool canShowAll = showAll;
        if (!showAll) {
          var width = constrains.crossAxisExtent - 16;
          var crossItems = width ~/ 200;
          if (width % 200 != 0) {
            crossItems += 1;
          }
          length = math.min(length, crossItems * 8);
          if (length == visible.length) {
            canShowAll = true;
          }
        }

        final latestChapterId = resolveLatestChapter(state.comic).id;

        return SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(
              child: ListTile(
                title: Text("Chapters".tl),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ChapterReadingOrderButton(
                      comicId: state.widget.id,
                      sourceKey: state.widget.sourceKey,
                      onChanged: () => setState(() {}),
                    ),
                    ChapterOrderButton(
                      comicId: state.widget.id,
                      sourceKey: state.widget.sourceKey,
                      onChanged: () => setState(() {}),
                    ),
                  ],
                ),
              ),
            ),
            SliverGrid(
              delegate: SliverChildBuilderDelegate(childCount: length, (
                context,
                i,
              ) {
                final rawIndex = visible[i];
                var key = chapters.ids.elementAt(rawIndex);
                var value = chapters[key]!;
                bool visited = (history?.readEpisode ?? {}).contains(
                  (rawIndex + 1).toString(),
                );
                final showNewBadge = _shouldShowNewChapterBadge(
                  chapterId: key,
                  latestChapterId: latestChapterId,
                  visited: visited,
                  followUpdateInfo: widget.followUpdateInfo,
                );
                return _ChapterCardWithBadge(
                  title: value,
                  visited: visited,
                  showNewBadge: showNewBadge,
                  backgroundColor: context.colorScheme.surfaceContainer,
                  borderRadius: 16,
                  onTap: () => state.read(rawIndex + 1),
                );
              }),
              gridDelegate: const SliverGridDelegateWithFixedHeight(
                maxCrossAxisExtent: 250,
                itemHeight: 48,
              ),
            ).sliverPadding(const EdgeInsets.symmetric(horizontal: 8)),
            if (!canShowAll)
              SliverToBoxAdapter(
                child: Align(
                  alignment: Alignment.center,
                  child: TextButton.icon(
                    icon: const Icon(Icons.arrow_drop_down),
                    onPressed: () {
                      setState(() {
                        showAll = true;
                      });
                    },
                    label: Text("${"Show all".tl} (${chapters.length})"),
                  ).paddingTop(12),
                ),
              ),
            const SliverToBoxAdapter(child: Divider()),
          ],
        );
      },
    );
  }
}

class _GroupedComicChapters extends StatefulWidget {
  const _GroupedComicChapters(this.history, {this.followUpdateInfo});

  final History? history;

  final FavoriteItemWithUpdateInfo? followUpdateInfo;

  @override
  State<_GroupedComicChapters> createState() => _GroupedComicChaptersState();
}

class _GroupedComicChaptersState extends State<_GroupedComicChapters>
    with SingleTickerProviderStateMixin {
  late _ComicPageState state;

  bool showAll = false;

  late History? history;

  late ComicChapters chapters;

  late TabController tabController;

  late int index;

  @override
  void initState() {
    super.initState();
    history = widget.history;
    if (history?.group != null) {
      index = history!.group! - 1;
    } else {
      index = 0;
    }
  }

  @override
  void didChangeDependencies() {
    state = context.findAncestorStateOfType<_ComicPageState>()!;
    chapters = state.comic.chapters!;
    tabController = TabController(
      initialIndex: index,
      length: chapters.groupCount,
      vsync: this,
    );
    tabController.addListener(onTabChange);
    super.didChangeDependencies();
  }

  void onTabChange() {
    if (index != tabController.index) {
      setState(() {
        index = tabController.index;
      });
    }
  }

  @override
  void didUpdateWidget(covariant _GroupedComicChapters oldWidget) {
    super.didUpdateWidget(oldWidget);
    setState(() {
      history = widget.history;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constrains) {
        var group = chapters.getGroupByIndex(index);
        final visible =
            ChapterOrder.forComic(
              state.widget.id,
              state.widget.sourceKey,
            ).apply(
              ChapterVisibility.grouped(
                chapters,
                hideDuplicates:
                    appdata.settings['hideDuplicateChapters'] == true,
              )[index],
              group.values,
            );
        int length = visible.length;
        bool canShowAll = showAll;
        if (!showAll) {
          var width = constrains.crossAxisExtent - 16;
          var crossItems = width ~/ 200;
          if (width % 200 != 0) {
            crossItems += 1;
          }
          length = math.min(length, crossItems * 8);
          if (length == visible.length) {
            canShowAll = true;
          }
        }

        final latestChapterId = resolveLatestChapter(state.comic).id;

        return SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(
              child: ListTile(
                title: Text("Chapters".tl),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ChapterReadingOrderButton(
                      comicId: state.widget.id,
                      sourceKey: state.widget.sourceKey,
                      onChanged: () => setState(() {}),
                    ),
                    ChapterOrderButton(
                      comicId: state.widget.id,
                      sourceKey: state.widget.sourceKey,
                      onChanged: () => setState(() {}),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: AppTabBar(
                withUnderLine: false,
                controller: tabController,
                tabs: chapters.groups
                    .map((e) => Tab(text: e.displayText))
                    .toList(),
              ),
            ),
            SliverPadding(padding: const EdgeInsets.only(top: 8)),
            SliverGrid(
              delegate: SliverChildBuilderDelegate(childCount: length, (
                context,
                i,
              ) {
                final rawLocalIndex = visible[i];
                var key = group.keys.elementAt(rawLocalIndex);
                var value = group[key]!;
                var chapterIndex = 0;
                for (var j = 0; j < chapters.groupCount; j++) {
                  if (j == index) {
                    chapterIndex += rawLocalIndex;
                    break;
                  }
                  chapterIndex += chapters.getGroupByIndex(j).length;
                }
                String rawIndex = (chapterIndex + 1).toString();
                String groupedIndex = "${index + 1}-${rawLocalIndex + 1}";
                bool visited = false;
                if (history != null) {
                  visited =
                      history!.readEpisode.contains(groupedIndex) ||
                      history!.readEpisode.contains(rawIndex);
                }
                final showNewBadge = _shouldShowNewChapterBadge(
                  chapterId: key,
                  latestChapterId: latestChapterId,
                  visited: visited,
                  followUpdateInfo: widget.followUpdateInfo,
                );
                return _ChapterCardWithBadge(
                  title: value,
                  visited: visited,
                  showNewBadge: showNewBadge,
                  backgroundColor: context.colorScheme.surfaceContainerLow,
                  borderRadius: 12,
                  onTap: () => state.read(chapterIndex + 1),
                );
              }),
              gridDelegate: const SliverGridDelegateWithFixedHeight(
                maxCrossAxisExtent: 250,
                itemHeight: 48,
              ),
            ).sliverPadding(const EdgeInsets.symmetric(horizontal: 8)),
            if (!canShowAll)
              SliverToBoxAdapter(
                child: Align(
                  alignment: Alignment.center,
                  child: TextButton.icon(
                    icon: const Icon(Icons.arrow_drop_down),
                    onPressed: () {
                      setState(() {
                        showAll = true;
                      });
                    },
                    label: Text("${"Show all".tl} (${group.length})"),
                  ).paddingTop(12),
                ),
              ),
            const SliverToBoxAdapter(child: Divider()),
          ],
        );
      },
    );
  }
}
