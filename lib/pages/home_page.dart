import 'package:flutter/material.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/home_layout.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/consts.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/read_later.dart';
import 'package:venera/foundation/random_comic_picker.dart';
import 'package:venera/foundation/reading_statistics.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/pages/comic_source_page.dart';
import 'package:venera/pages/downloading_page.dart';
import 'package:venera/pages/follow_updates_page.dart';
import 'package:venera/pages/history_page.dart';
import 'package:venera/pages/image_favorites_page/image_favorites_page.dart';
import 'package:venera/pages/search_page.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/import_comic.dart';
import 'package:venera/utils/tags_translation.dart';
import 'package:venera/utils/translations.dart';

import 'favorites/favorites_page.dart';
import 'local_comics_page.dart';
import 'read_later_page.dart';
import 'reading_statistics_page.dart';

bool _compactHome(BuildContext context) =>
    HomeLayout.fromJson(appdata.settings['homeLayout']).compact;

// Each preview tile has two pixels of padding above and below its cover.
double _homeCoverHeight(BuildContext context) =>
    _compactHome(context) ? 108 : 132;

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appdata.settings,
    builder: (context, _) => _buildHome(context),
  );

  Widget _buildHome(BuildContext context) {
    final layout = HomeLayout.fromJson(appdata.settings['homeLayout']);
    const modules = <String, Widget>{
      'search': _SearchBar(),
      'sync': _SyncDataWidget(),
      'random': _RandomComicAction(),
      'history': _History(),
      'readLater': _ReadLater(),
      'statistics': _ReadingStatisticsPreview(),
      'local': _Local(),
      'updates': FollowUpdatesWidget(),
      'sources': _ComicSourceWidget(),
      'images': ImageFavorites(),
    };
    var widget = SmoothCustomScrollView(
      slivers: [
        SliverPadding(padding: EdgeInsets.only(top: context.padding.top)),
        for (final id in layout.order)
          if (!layout.hidden.contains(id) || id == 'sync')
            SliverVisibility(
              key: ValueKey(id),
              visible: !layout.hidden.contains(id),
              // The sync module also observes lifecycle resume events.
              maintainState: id == 'sync',
              sliver:
                  modules[id] ??
                  _FavoriteFolderPreview(folder: layout.folders[id]!),
            ),
        SliverPadding(padding: EdgeInsets.only(top: context.padding.bottom)),
      ],
    );
    return Theme(
      data: Theme.of(context).copyWith(
        visualDensity: layout.compact
            ? VisualDensity.compact
            : Theme.of(context).visualDensity,
        listTileTheme: Theme.of(context).listTileTheme.copyWith(
          dense: layout.compact,
          minVerticalPadding: layout.compact ? 0 : null,
        ),
      ),
      child: context.width > changePoint ? widget.paddingHorizontal(8) : widget,
    );
  }
}

class _RandomComicAction extends StatelessWidget {
  const _RandomComicAction();

  Future<void> _pick(BuildContext context) async {
    final folders = LocalFavoritesManager().folderNames;
    final initial = RandomComicFilter.load(folders);
    var submitted = false;
    final result = await showDialog<Comic?>(
      context: context,
      builder: (context) {
        var collection = initial.collection;
        var folder = initial.folder;
        var status = initial.status;
        return StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            title: Text('Random comic'.tl),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<RandomComicCollection>(
                  key: ValueKey('random-collection-$collection'),
                  initialValue: collection,
                  decoration: InputDecoration(labelText: 'From'.tl),
                  items: [
                    DropdownMenuItem(
                      value: RandomComicCollection.favorites,
                      child: Text('Favorites'.tl),
                    ),
                    DropdownMenuItem(
                      value: RandomComicCollection.history,
                      child: Text('History'.tl),
                    ),
                    DropdownMenuItem(
                      value: RandomComicCollection.local,
                      child: Text('Local'.tl),
                    ),
                  ],
                  onChanged: (value) => setState(() {
                    collection = value ?? RandomComicCollection.favorites;
                    if (collection != RandomComicCollection.favorites) {
                      folder = '';
                    }
                  }),
                ),
                if (collection == RandomComicCollection.favorites)
                  DropdownButtonFormField<String>(
                    key: ValueKey('random-folder-$folder'),
                    initialValue: folder,
                    decoration: InputDecoration(labelText: 'Folder'.tl),
                    items: [
                      DropdownMenuItem(value: '', child: Text('All'.tl)),
                      ...folders.map(
                        (name) =>
                            DropdownMenuItem(value: name, child: Text(name)),
                      ),
                    ],
                    onChanged: (value) => setState(() => folder = value ?? ''),
                  ),
                DropdownButtonFormField<RandomComicStatus>(
                  key: ValueKey('random-status-$status'),
                  initialValue: status,
                  decoration: InputDecoration(labelText: 'Status'.tl),
                  items: [
                    DropdownMenuItem(
                      value: RandomComicStatus.any,
                      child: Text('Any'.tl),
                    ),
                    DropdownMenuItem(
                      value: RandomComicStatus.notStarted,
                      child: Text('Not started'.tl),
                    ),
                    DropdownMenuItem(
                      value: RandomComicStatus.inProgress,
                      child: Text('In progress'.tl),
                    ),
                    DropdownMenuItem(
                      value: RandomComicStatus.completed,
                      child: Text('Completed'.tl),
                    ),
                  ],
                  onChanged: (value) =>
                      setState(() => status = value ?? RandomComicStatus.any),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text('Cancel'.tl),
              ),
              TextButton(
                onPressed: () {
                  RandomComicFilter(
                    collection: collection,
                    folder: folder,
                    status: status,
                  ).save();
                  Navigator.of(context).pop();
                },
                child: Text('Save preferences'.tl),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.shuffle),
                label: Text('Pick'.tl),
                onPressed: () {
                  submitted = true;
                  RandomComicFilter(
                    collection: collection,
                    folder: folder,
                    status: status,
                  ).save();
                  final candidates = switch (collection) {
                    RandomComicCollection.history => RandomComicPicker.history(),
                    RandomComicCollection.local => RandomComicPicker.local(),
                    RandomComicCollection.favorites =>
                      RandomComicPicker.favorites(
                        folder.isEmpty ? null : folder,
                      ),
                  };
                  Navigator.of(
                    context,
                  ).pop(RandomComicPicker.pick(candidates, status: status));
                },
              ),
            ],
          ),
        );
      },
    );
    if (!submitted) return;
    final comic = result;
    if (comic == null) {
      context.showMessage(message: 'No random comic candidate'.tl);
      return;
    }
    if (comic is LocalComic) {
      comic.read();
    } else {
      context.to(
        () => ComicPage(
          id: comic.id,
          sourceKey: comic.sourceKey,
          cover: comic.cover,
          title: comic.title,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: ListTile(
      leading: const Icon(Icons.shuffle),
      title: Text('Random comic'.tl),
      onTap: () => _pick(context),
    ),
  );
}

class _ReadLater extends StatefulWidget {
  const _ReadLater();
  @override
  State<_ReadLater> createState() => _ReadLaterState();
}

class _ReadLaterState extends State<_ReadLater> {
  List<ReadLaterComic> comics = ReadLaterManager().getAll();
  @override
  void initState() {
    super.initState();
    ReadLaterManager().addListener(_update);
  }

  @override
  void dispose() {
    ReadLaterManager().removeListener(_update);
    super.dispose();
  }

  void _update() {
    if (mounted) setState(() => comics = ReadLaterManager().getAll());
  }

  @override
  Widget build(BuildContext context) {
    if (comics.isEmpty) return const SliverPadding(padding: EdgeInsets.zero);
    return SliverToBoxAdapter(
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: _compactHome(context) ? 3 : 8,
        ),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: .6,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.watch_later_outlined),
              title: Text('Read later'.tl),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => context.to(() => const ReadLaterPage()),
            ),
            SizedBox(
              height: _homeCoverHeight(context) + 4,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: comics.length,
                itemBuilder: (context, index) => SimpleComicTile(
                  coverHeight: _homeCoverHeight(context),
                  comic: comics[index],
                  onTap: () => context.to(
                    () => ComicPage(
                      id: comics[index].id,
                      sourceKey: comics[index].sourceKey,
                      cover: comics[index].cover,
                      title: comics[index].title,
                    ),
                  ),
                ).paddingHorizontal(8).paddingVertical(2),
              ),
            ).paddingHorizontal(8).paddingBottom(8),
          ],
        ),
      ),
    );
  }
}

class _ReadingStatisticsPreview extends StatefulWidget {
  const _ReadingStatisticsPreview();

  @override
  State<_ReadingStatisticsPreview> createState() =>
      _ReadingStatisticsPreviewState();
}

class _ReadingStatisticsPreviewState extends State<_ReadingStatisticsPreview> {
  final manager = ReadingStatisticsManager();

  @override
  void initState() {
    super.initState();
    manager.addListener(_update);
  }

  @override
  void dispose() {
    manager.removeListener(_update);
    super.dispose();
  }

  void _update() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final week = [
      for (var i = 6; i >= 0; i--)
        manager.durationForDay(DateTime(now.year, now.month, now.day - i)),
    ];
    final weekTotal = week.fold(0, (sum, value) => sum + value);
    final maximum = week.fold(0, (max, value) => value > max ? value : max);

    return SliverToBoxAdapter(
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: _compactHome(context) ? 3 : 8,
        ),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: .6,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.insights_outlined),
              title: Text('Reading statistics'.tl),
              subtitle: Text(
                manager.isRecordingEnabled
                    ? '${'Last 7 days'.tl}: ${formatReadingDuration(weekTotal)}'
                    : 'Reading statistics paused'.tl,
              ),
              trailing: const Icon(Icons.arrow_right),
              onTap: () => context.to(() => const ReadingStatisticsPage()),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: _PreviewMetric(
                      label: 'Today'.tl,
                      value: formatReadingDuration(week.last),
                    ),
                  ),
                  Expanded(
                    child: _PreviewMetric(
                      label: 'Last 7 days'.tl,
                      value: formatReadingDuration(weekTotal),
                    ),
                  ),
                  Expanded(
                    child: _PreviewMetric(
                      label: 'Total'.tl,
                      value: formatReadingDuration(manager.totalDuration()),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 74,
                    height: 42,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (final value in week)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 1,
                              ),
                              child: FractionallySizedBox(
                                heightFactor: maximum == 0
                                    ? .04
                                    : (value / maximum).clamp(.04, 1.0),
                                alignment: Alignment.bottomCenter,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).colorScheme.primary
                                        .withValues(alpha: .72),
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewMetric extends StatelessWidget {
  const _PreviewMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: ts.s12),
      const SizedBox(height: 4),
      Text(value, style: ts.s16),
    ],
  );
}

class _SearchBar extends StatelessWidget {
  const _SearchBar();

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Container(
        height: _compactHome(context) ? 40 : (App.isMobile ? 52 : 46),
        width: double.infinity,
        margin: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: _compactHome(context) ? 3 : 8,
        ),
        child: Material(
          color: context.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(32),
          child: InkWell(
            borderRadius: BorderRadius.circular(32),
            onTap: () {
              context.to(() => const SearchPage());
            },
            child: Row(
              children: [
                const SizedBox(width: 16),
                const Icon(Icons.search),
                const SizedBox(width: 8),
                Text('Search'.tl, style: ts.s16),
                const Spacer(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SyncDataWidget extends StatefulWidget {
  const _SyncDataWidget();

  @override
  State<_SyncDataWidget> createState() => _SyncDataWidgetState();
}

class _SyncDataWidgetState extends State<_SyncDataWidget>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    DataSync().addListener(update);
    WidgetsBinding.instance.addObserver(this);
    lastCheck = DateTime.now();
  }

  void update() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    super.dispose();
    DataSync().removeListener(update);
    WidgetsBinding.instance.removeObserver(this);
  }

  late DateTime lastCheck;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      if (DataSync().isEnabled &&
          DateTime.now().difference(lastCheck) > const Duration(minutes: 10)) {
        lastCheck = DateTime.now();
        DataSync().downloadData();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (!DataSync().isConfigured) {
      child = const SliverPadding(padding: EdgeInsets.zero);
    } else if (DataSync().isUploading || DataSync().isDownloading) {
      child = SliverToBoxAdapter(
        child: Container(
          margin: EdgeInsets.symmetric(
            horizontal: 8,
            vertical: _compactHome(context) ? 3 : 8,
          ),
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).colorScheme.primary),
            borderRadius: BorderRadius.circular(8),
          ),
          child: ListTile(
            leading: const Icon(Icons.sync),
            title: Text(
              DataSync().isDownloading
                  ? 'Downloading'.tl
                  : DataSync().uploadQueued
                  ? 'Upload queued'.tl
                  : 'Uploading data...'.tl,
            ),
            trailing: const CircularProgressIndicator(
              strokeWidth: 2,
            ).fixWidth(18).fixHeight(18),
          ),
        ),
      );
    } else {
      child = SliverToBoxAdapter(
        child: Container(
          margin: EdgeInsets.symmetric(
            horizontal: 8,
            vertical: _compactHome(context) ? 3 : 8,
          ),
          decoration: BoxDecoration(
            border: Border.all(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: ListTile(
            leading: const Icon(Icons.sync),
            title: Text('Sync Data'.tl),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (DataSync().lastError != null)
                  InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      final message = DataSync()
                          .lastError!
                          .replaceFirst(DataSync.remoteNewerPrefix, '')
                          .trim();
                      showDialogMessage(
                        App.rootContext,
                        "Error".tl,
                        message,
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: context.colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.error_outline,
                            color: Colors.red,
                            size: 18,
                          ),
                          const SizedBox(width: 4),
                          Text('Error'.tl, style: ts.s12),
                        ],
                      ),
                    ),
                  ).paddingRight(4),
                IconButton(
                  tooltip: 'Upload'.tl,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  onPressed: () async {
                    final res = await DataSync().uploadData(force: true);
                    if (!context.mounted) return;
                    if (res.error &&
                        DataSync.isRemoteNewerError(res.errorMessage)) {
                      final decision = await showDialog<String>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: Text('Remote backup is newer'.tl),
                          content: Text(
                            'A newer backup already exists on WebDAV (@detail).\n\nUploading now will advance the version and may prune today\'s previous backup. Download first to stay safe, or confirm overwrite.'
                                .tlParams({
                                  'detail': res.errorMessage!
                                      .replaceFirst(
                                        DataSync.remoteNewerPrefix,
                                        '',
                                      )
                                      .trim(),
                                }),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: Text('Cancel'.tl),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, 'upload'),
                              child: Text('Upload anyway'.tl),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, 'download'),
                              child: Text('Download'.tl),
                            ),
                          ],
                        ),
                      );
                      if (decision == 'download') {
                        await DataSync().downloadData();
                      } else if (decision == 'upload') {
                        await DataSync().uploadData(
                          force: true,
                          allowOverwriteNewer: true,
                        );
                      }
                    }
                  },
                ),
                IconButton(
                  tooltip: 'Download'.tl,
                  icon: const Icon(Icons.cloud_download_outlined),
                  onPressed: () async {
                    DataSync().downloadData();
                  },
                ),
              ],
            ),
          ),
        ),
      );
    }
    return SliverAnimatedPaintExtent(
      duration: const Duration(milliseconds: 200),
      child: child,
    );
  }
}

class _History extends StatefulWidget {
  const _History();

  @override
  State<_History> createState() => _HistoryState();
}

class _HistoryState extends State<_History> {
  late List<History> history;
  late int count;

  void onHistoryChange() {
    if (mounted) {
      setState(() {
        history = HistoryManager().getRecent();
        count = HistoryManager().count();
      });
    }
  }

  @override
  void initState() {
    history = HistoryManager().getRecent();
    count = HistoryManager().count();
    HistoryManager().addListener(onHistoryChange);
    super.initState();
  }

  @override
  void dispose() {
    HistoryManager().removeListener(onHistoryChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: _compactHome(context) ? 3 : 8,
        ),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.6,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            context.to(() => const HistoryPage());
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: _compactHome(context) ? 40 : 56,
                child: Row(
                  children: [
                    Center(child: Text('History'.tl, style: ts.s18)),
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(count.toString(), style: ts.s12),
                    ),
                    const Spacer(),
                    const Icon(Icons.arrow_right),
                  ],
                ),
              ).paddingHorizontal(16),
              if (history.isNotEmpty)
                SizedBox(
                  height: _homeCoverHeight(context) + 4,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemCount: history.length,
                    itemBuilder: (context, index) {
                      final heroID =
                          'history:${history[index].sourceKey}:${history[index].id}'
                              .hashCode;
                      return SimpleComicTile(
                        coverHeight: _homeCoverHeight(context),
                        comic: history[index],
                        heroID: heroID,
                        onTap: () {
                          context.to(
                            () => ComicPage(
                              id: history[index].id,
                              sourceKey: history[index].type.sourceKey,
                              cover: history[index].cover,
                              title: history[index].title,
                              heroID: heroID,
                            ),
                          );
                        },
                      ).paddingHorizontal(8).paddingVertical(2);
                    },
                  ),
                ).paddingHorizontal(8).paddingBottom(16),
            ],
          ),
        ),
      ),
    );
  }
}

class _Local extends StatefulWidget {
  const _Local();

  @override
  State<_Local> createState() => _LocalState();
}

class _LocalState extends State<_Local> {
  late List<LocalComic> local;
  late int count;

  void onLocalComicsChange() {
    setState(() {
      local = LocalManager().getRecent();
      count = LocalManager().count;
    });
  }

  @override
  void initState() {
    local = LocalManager().getRecent();
    count = LocalManager().count;
    LocalManager().addListener(onLocalComicsChange);
    HistoryManager().addListener(onLocalComicsChange);
    ComicSourceManager().addListener(onLocalComicsChange);
    super.initState();
  }

  @override
  void dispose() {
    LocalManager().removeListener(onLocalComicsChange);
    HistoryManager().removeListener(onLocalComicsChange);
    ComicSourceManager().removeListener(onLocalComicsChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: _compactHome(context) ? 3 : 8,
        ),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.6,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            context.to(() => const LocalComicsPage());
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: _compactHome(context) ? 40 : 56,
                child: Row(
                  children: [
                    Center(child: Text('Local'.tl, style: ts.s18)),
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(count.toString(), style: ts.s12),
                    ),
                    const Spacer(),
                    const Icon(Icons.arrow_right),
                  ],
                ),
              ).paddingHorizontal(16),
              if (local.isNotEmpty)
                SizedBox(
                  height: _homeCoverHeight(context) + 4,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemCount: local.length,
                    itemBuilder: (context, index) {
                      final heroID =
                          'local:${local[index].sourceKey}:${local[index].id}'
                              .hashCode;
                      return SimpleComicTile(
                        coverHeight: _homeCoverHeight(context),
                        comic: local[index],
                        heroID: heroID,
                        onTap: () {
                          context.to(
                            () => ComicPage(
                              id: local[index].id,
                              sourceKey: local[index].sourceKey,
                              cover: local[index].cover,
                              title: local[index].title,
                              heroID: heroID,
                            ),
                          );
                        },
                      ).paddingHorizontal(8).paddingVertical(2);
                    },
                  ),
                ).paddingHorizontal(8),
              Row(
                children: [
                  if (LocalManager().downloadingTasks.isNotEmpty)
                    Button.outlined(
                      child: Row(
                        children: [
                          if (!LocalManager().downloadingTasks.any(
                            (task) => task.isRunning,
                          ))
                            const Icon(Icons.pause_circle_outline, size: 18)
                          else
                            const _AnimatedDownloadingIcon(),
                          const SizedBox(width: 8),
                          Text(
                            "@a Tasks".tlParams({
                              'a': LocalManager().downloadingTasks.length,
                            }),
                          ),
                        ],
                      ),
                      onPressed: () {
                        showPopUpWidget(context, const DownloadingPage());
                      },
                    ),
                  const Spacer(),
                  Button.filled(onPressed: import, child: Text("Import".tl)),
                ],
              ).paddingHorizontal(16).paddingVertical(8),
            ],
          ),
        ),
      ),
    );
  }

  void import() {
    showDialog(
      barrierDismissible: false,
      context: App.rootContext,
      builder: (context) {
        return const _ImportComicsWidget();
      },
    );
  }
}

class _ImportComicsWidget extends StatefulWidget {
  const _ImportComicsWidget();

  @override
  State<_ImportComicsWidget> createState() => _ImportComicsWidgetState();
}

class _ImportComicsWidgetState extends State<_ImportComicsWidget> {
  int type = 0;

  bool loading = false;

  var key = GlobalKey();

  var height = 200.0;

  var folders = LocalFavoritesManager().folderNames;

  String? selectedFolder;

  bool copyToLocalFolder = true;

  bool cancelled = false;
  bool _started = false;
  bool _dismissedBeforeStart = false;

  @override
  void dispose() {
    loading = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String info = [
      "Select a directory which contains the comic files.".tl,
      "Select a directory which contains the comic directories.".tl,
      "Select an archive file (cbz, zip, 7z, cb7)".tl,
      "Select a directory which contains multiple archive files.".tl,
      "Select a PDF file (.pdf)".tl,
      "Select a directory which contains multiple PDF files.".tl,
      "Select an EhViewer database and a download folder.".tl,
      "Scan the current local path and restore the local database.".tl,
    ][type];
    List<String> importMethods = [
      "Single Comic".tl,
      "Multiple Comics".tl,
      "An archive file".tl,
      "Multiple archive files".tl,
      "A PDF file".tl,
      "Multiple PDF files".tl,
      "EhViewer downloads".tl,
      "Restore local downloads".tl,
    ];

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_started) {
          _dismissedBeforeStart = true;
        }
      },
      child: ContentDialog(
      dismissible: true,
      title: "Import Comics".tl,
      content: loading
          ? SizedBox(
              width: 600,
              height: height,
              child: const Center(child: CircularProgressIndicator()),
            )
          : RadioGroup<int>(
              groupValue: type,
              onChanged: (value) {
                setState(() {
                  type = value ?? type;
                  if (type == 7) {
                    selectedFolder = null;
                  }
                });
              },
              child: Column(
                key: key,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(width: 600),
                  ...List.generate(importMethods.length, (index) {
                    return RadioListTile<int>(
                      title: Text(importMethods[index]),
                      value: index,
                    );
                  }),
                  if (type != 6 && type != 7)
                    ListTile(
                      title: Text("Add to favorites".tl),
                      trailing: Select(
                        current: selectedFolder,
                        values: folders,
                        minWidth: 112,
                        onTap: (v) {
                          setState(() {
                            selectedFolder = folders[v];
                          });
                        },
                      ),
                    ).paddingHorizontal(8),
                  if (!App.isIOS &&
                      !App.isMacOS &&
                      (type == 0 || type == 1 || type == 6))
                    CheckboxListTile(
                      enabled: true,
                      title: Text("Copy to app local path".tl),
                      value: copyToLocalFolder,
                      onChanged: (v) {
                        setState(() {
                          copyToLocalFolder = !copyToLocalFolder;
                        });
                      },
                    ).paddingHorizontal(8),
                  const SizedBox(height: 8),
                  Text(info).paddingHorizontal(24),
                ],
              ),
            ),
      actions: [
        Button.text(
          child: Row(
            children: [
              Icon(
                Icons.help_outline,
                size: 18,
                color: context.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Text("help".tl),
            ],
          ),
          onPressed: () {
            launchUrlString(
              "https://github.com/venera-app/venera/blob/master/doc/import_comic.md",
            );
          },
        ).fixWidth(90).paddingRight(8),
        Button.filled(
          isLoading: loading,
          onPressed: selectAndImport,
          child: Text("Select".tl),
        ),
      ],
    ),
    );
  }

  void selectAndImport() async {
    if (loading) return;
    height = key.currentContext!.size!.height;

    setState(() {
      loading = true;
    });
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    var importer = ImportComic(
      selectedFolder: selectedFolder,
      copyToLocal: copyToLocalFolder,
      onStarted: () {
        if (_dismissedBeforeStart) return false;
        _started = true;
        if (mounted && route != null && route.isActive) {
          navigator.removeRoute(route);
        }
        return true;
      },
    );
    var result = switch (type) {
      0 => await importer.directory(true),
      1 => await importer.directory(false),
      2 => await importer.cbz(),
      3 => await importer.multipleCbz(),
      4 => await importer.pdf(),
      5 => await importer.multiplePdf(),
      6 => await importer.ehViewer(),
      7 => await importer.localDownloads(),
      int() => true,
    };
    if (!mounted) return;
    if (result) {
      context.pop();
    } else {
      setState(() {
        loading = false;
      });
    }
  }
}

class _ComicSourceWidget extends StatefulWidget {
  const _ComicSourceWidget();

  @override
  State<_ComicSourceWidget> createState() => _ComicSourceWidgetState();
}

class _ComicSourceWidgetState extends State<_ComicSourceWidget> {
  // Single chip row (24px) + bottom padding (16px); exact wrap height depends
  // on loaded source names and viewport width.
  static const _kPlaceholderChipRowHeight = 40.0;

  late List<String> comicSources;

  void onComicSourceChange() {
    if (!mounted) return;
    setState(() {
      comicSources = ComicSource.all().map((e) => e.name).toList();
    });
  }

  @override
  void initState() {
    comicSources = ComicSource.all().map((e) => e.name).toList();
    ComicSourceManager().addListener(onComicSourceChange);
    super.initState();
  }

  @override
  void dispose() {
    ComicSourceManager().removeListener(onComicSourceChange);
    super.dispose();
  }

  int get _availableUpdates {
    int c = 0;
    ComicSourceManager().availableUpdates.forEach((key, version) {
      var source = ComicSource.find(key);
      if (source != null) {
        if (compareSemVer(version, source.version)) {
          c++;
        }
      }
    });
    return c;
  }

  @override
  Widget build(BuildContext context) {
    final manager = ComicSourceManager();
    final hideCount =
        comicSources.isEmpty &&
        (manager.isInitializing || manager.hasInitializationError);
    final reserveChipRow =
        comicSources.isEmpty &&
        manager.isInitializing &&
        manager.hasConfiguredSources;
    return SliverToBoxAdapter(
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: _compactHome(context) ? 3 : 8,
        ),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.6,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            context.to(() => const ComicSourcePage());
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: _compactHome(context) ? 40 : 56,
                child: Row(
                  children: [
                    Center(child: Text('Comic Source'.tl, style: ts.s18)),
                    if (!hideCount)
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          comicSources.length.toString(),
                          style: ts.s12,
                        ),
                      ),
                    const Spacer(),
                    const Icon(Icons.arrow_right),
                  ],
                ),
              ).paddingHorizontal(16),
              if (comicSources.isNotEmpty)
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    runSpacing: 8,
                    spacing: 8,
                    children: comicSources.map((e) {
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(e),
                      );
                    }).toList(),
                  ).paddingHorizontal(16).paddingBottom(16),
                )
              else if (reserveChipRow)
                const SizedBox(
                  width: double.infinity,
                  height: _kPlaceholderChipRowHeight,
                ),
              if (_availableUpdates > 0)
                Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: context.colorScheme.outlineVariant,
                          width: 0.6,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.update,
                            color: context.colorScheme.primary,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            "@c updates".tlParams({'c': _availableUpdates}),
                            style: ts.withColor(context.colorScheme.primary),
                          ),
                        ],
                      ),
                    )
                    .toAlign(Alignment.centerLeft)
                    .paddingHorizontal(16)
                    .paddingBottom(8),
            ],
          ),
        ),
      ),
    );
  }
}

class _AnimatedDownloadingIcon extends StatefulWidget {
  const _AnimatedDownloadingIcon();

  @override
  State<_AnimatedDownloadingIcon> createState() =>
      __AnimatedDownloadingIconState();
}

class __AnimatedDownloadingIconState extends State<_AnimatedDownloadingIcon>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      lowerBound: -1,
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: Theme.of(context).colorScheme.primary,
                width: 2,
              ),
            ),
          ),
          clipBehavior: Clip.hardEdge,
          child: Transform.translate(
            offset: Offset(0, 18 * _controller.value),
            child: Icon(
              Icons.arrow_downward,
              size: 16,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        );
      },
    );
  }
}

class ImageFavorites extends StatefulWidget {
  const ImageFavorites({super.key});

  @override
  State<ImageFavorites> createState() => _ImageFavoritesState();
}

class _ImageFavoritesState extends State<ImageFavorites> {
  ImageFavoritesComputed? imageFavoritesCompute;

  int displayType = 0;

  void refreshImageFavorites() async {
    try {
      imageFavoritesCompute =
          await ImageFavoriteManager.computeImageFavorites();
      if (mounted) {
        setState(() {});
      }
    } catch (e, stackTrace) {
      Log.error("Unhandled Exception", e.toString(), stackTrace);
    }
  }

  @override
  void initState() {
    refreshImageFavorites();
    ImageFavoriteManager().addListener(refreshImageFavorites);
    super.initState();
  }

  @override
  void dispose() {
    ImageFavoriteManager().removeListener(refreshImageFavorites);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    bool hasData =
        imageFavoritesCompute != null && !imageFavoritesCompute!.isEmpty;
    return SliverToBoxAdapter(
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: _compactHome(context) ? 3 : 8,
        ),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.6,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            context.to(() => const ImageFavoritesPage());
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: _compactHome(context) ? 40 : 56,
                child: Row(
                  children: [
                    Center(child: Text('Image Favorites'.tl, style: ts.s18)),
                    if (hasData)
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          imageFavoritesCompute!.count.toString(),
                          style: ts.s12,
                        ),
                      ),
                    const Spacer(),
                    const Icon(Icons.arrow_right),
                  ],
                ),
              ).paddingHorizontal(16),
              if (hasData)
                Row(
                  children: [
                    const Spacer(),
                    buildTypeButton(0, "Tags".tl),
                    const Spacer(),
                    buildTypeButton(1, "Authors".tl),
                    const Spacer(),
                    buildTypeButton(2, "Comics".tl),
                    const Spacer(),
                  ],
                ),
              if (hasData) const SizedBox(height: 8),
              if (hasData)
                buildChart(switch (displayType) {
                  0 => imageFavoritesCompute!.tags,
                  1 => imageFavoritesCompute!.authors,
                  2 => imageFavoritesCompute!.comics,
                  _ => [],
                }).paddingHorizontal(16).paddingBottom(16),
            ],
          ),
        ),
      ),
    );
  }

  Widget buildTypeButton(int type, String text) {
    const radius = 24.0;
    return InkWell(
      borderRadius: BorderRadius.circular(radius),
      onTap: () async {
        setState(() {
          displayType = type;
        });
        await Future.delayed(const Duration(milliseconds: 20));
        var scrollController = ScrollState.of(context).controller;
        scrollController.animateTo(
          scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.ease,
        );
      },
      child: AnimatedContainer(
        width: 96,
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: displayType == type
              ? context.colorScheme.primaryContainer
              : null,
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.6,
          ),
          borderRadius: BorderRadius.circular(radius),
        ),
        duration: const Duration(milliseconds: 200),
        child: Center(child: Text(text, style: ts.s16)),
      ),
    );
  }

  Widget buildChart(List<TextWithCount> data) {
    if (data.isEmpty) {
      return const SizedBox();
    }
    var maxCount = data.map((e) => e.count).reduce((a, b) => a > b ? a : b);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: 164),
      child: SingleChildScrollView(
        child: Column(
          key: ValueKey(displayType),
          children: data.map((e) {
            return _ChartLine(
              text: e.text,
              count: e.count,
              maxCount: maxCount,
              enableTranslation: displayType != 2,
              onTap: (text) {
                context.to(() => ImageFavoritesPage(initialKeyword: text));
              },
            );
          }).toList(),
        ),
      ),
    );
  }
}

class _ChartLine extends StatefulWidget {
  const _ChartLine({
    required this.text,
    required this.count,
    required this.maxCount,
    required this.enableTranslation,
    this.onTap,
  });

  final String text;

  final int count;

  final int maxCount;

  final bool enableTranslation;

  final void Function(String text)? onTap;

  @override
  State<_ChartLine> createState() => __ChartLineState();
}

class __ChartLineState extends State<_ChartLine>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 0,
    )..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var text = widget.text;
    var enableTranslation =
        App.locale.countryCode == 'CN' && widget.enableTranslation;
    if (enableTranslation) {
      text = text.translateTagsToCN;
    }
    if (widget.enableTranslation && text.contains(':')) {
      text = text.split(':').last;
    }
    return Row(
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () {
            widget.onTap?.call(widget.text);
          },
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis)
              .paddingHorizontal(4)
              .toAlign(Alignment.centerLeft)
              .fixWidth(context.width > 600 ? 120 : 80)
              .fixHeight(double.infinity),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constrains) {
              var width = constrains.maxWidth * widget.count / widget.maxCount;
              return AnimatedBuilder(
                animation: _controller,
                builder: (context, child) {
                  return Container(
                    width: width * _controller.value,
                    height: 18,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      gradient: LinearGradient(
                        colors: context.isDarkMode
                            ? [Colors.blue.shade800, Colors.blue.shade500]
                            : [Colors.blue.shade300, Colors.blue.shade600],
                      ),
                    ),
                  ).toAlign(Alignment.centerLeft);
                },
              );
            },
          ),
        ),
        const SizedBox(width: 8),
        Text(
          widget.count.toString(),
          style: ts.s12,
        ).fixWidth(context.width > 600 ? 60 : 30),
      ],
    ).fixHeight(28);
  }
}

class _FavoriteFolderPreview extends StatelessWidget {
  const _FavoriteFolderPreview({required this.folder});
  final String folder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: LocalFavoritesManager(),
    builder: (context, _) {
      final manager = LocalFavoritesManager();
      final exists = manager.folderNames.contains(folder);
      final comics = exists
          ? manager.getFolderComics(folder)
          : <FavoriteItem>[];
      return SliverToBoxAdapter(
        child: Container(
          margin: EdgeInsets.symmetric(
            horizontal: 8,
            vertical: _compactHome(context) ? 3 : 8,
          ),
          decoration: BoxDecoration(
            border: Border.all(
              color: Theme.of(context).colorScheme.outlineVariant,
              width: .6,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(folder),
                trailing: exists ? const Icon(Icons.arrow_right) : null,
                onTap: exists
                    ? () => context.to(
                        () => FavoritesPage(initialLocalFolder: folder),
                      )
                    : null,
                subtitle: !exists
                    ? Text('Favorite folder unavailable'.tl)
                    : null,
              ),
              if (comics.isEmpty && exists)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text('No comics'.tl),
                ),
              if (comics.isNotEmpty)
                SizedBox(
                  height: _homeCoverHeight(context) + 4,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemCount: comics.length,
                    itemBuilder: (context, index) => SimpleComicTile(
                      coverHeight: _homeCoverHeight(context),
                      comic: comics[index],
                      onTap: () => context.to(
                        () => ComicPage(
                          id: comics[index].id,
                          sourceKey: comics[index].sourceKey,
                          cover: comics[index].cover,
                          title: comics[index].title,
                        ),
                      ),
                    ).paddingHorizontal(8).paddingVertical(2),
                  ),
                ).paddingBottom(_compactHome(context) ? 4 : 8),
            ],
          ),
        ),
      );
    },
  );
}
