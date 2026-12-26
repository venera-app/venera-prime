part of 'comic_page.dart';

abstract mixin class _ComicPageActions {
  void update();

  void refreshLocalFavoriteState();

  ComicDetails get comic;

  ComicSource get comicSource => ComicSource.find(comic.sourceKey)!;

  History? get history;

  bool isLiking = false;

  bool isLiked = false;

  void likeOrUnlike() async {
    if (isLiking) return;
    isLiking = true;
    update();
    var res = await comicSource.likeOrUnlikeComic!(comic.id, isLiked);
    if (res.error) {
      App.rootContext.showMessage(message: res.errorMessage!);
    } else {
      isLiked = !isLiked;
    }
    isLiking = false;
    update();
  }

  /// whether the comic is added to local favorite
  bool isAddToLocalFav = false;

  /// whether the comic is favorite on the server
  bool isFavorite = false;

  FavoriteItem _toFavoriteItem() {
    var tags = <String>[];
    for (var e in comic.tags.entries) {
      tags.addAll(e.value.map((tag) => '${e.key}:$tag'));
    }
    return FavoriteItem(
      id: comic.id,
      name: comic.title,
      coverPath: comic.cover,
      author: comic.subTitle ?? comic.uploader ?? '',
      type: comic.comicType,
      tags: tags,
    );
  }

  FavoriteUpdateMetadata _buildUpdateMetadata() {
    final latest = resolveLatestChapter(comic);
    return FavoriteUpdateMetadata(
      updateTime: comic.findUpdateTime(),
      chapterIds: comic.chapters?.ids.toList(),
      latestChapterName: latest.title,
    );
  }

  void onTapFavoriteButton() {
    switch (FavoriteSettings.buttonAction) {
      case FavoriteButtonAction.direct:
        directFavorite();
      case FavoriteButtonAction.openPanelWithDefault:
        openFavPanel(autoSelectDefault: true);
      case FavoriteButtonAction.openPanel:
        openFavPanel(autoSelectDefault: false);
    }
  }

  void openFavPanel({bool autoSelectDefault = false}) {
    unawaited(
      DataSync.runBatched(() async {
        final metadata = _buildUpdateMetadata();
        if (autoSelectDefault &&
            !LocalFavoritesManager().isExist(comic.id, comic.comicType)) {
          final manager = LocalFavoritesManager();
          final defaultFolder = manager.getOrCreateDefaultFavoriteFolder();
          manager.addComicWithMetadata(
            defaultFolder,
            _toFavoriteItem(),
            metadata: metadata,
          );
          refreshLocalFavoriteState();
          update();
        }
        await showSideBar(
          App.rootContext,
          _FavoritePanel(
            cid: comic.id,
            type: comic.comicType,
            isFavorite: isFavorite,
            onFavorite: (local, network) {
              if (network != null) {
                isFavorite = network;
              }
              if (local != null) {
                isAddToLocalFav = local;
              }
              refreshLocalFavoriteState();
              update();
            },
            favoriteItem: _toFavoriteItem(),
            updateMetadata: metadata,
          ),
        );
      }),
    );
  }

  void directFavorite() {
    final folder = LocalFavoritesManager().getOrCreateDefaultFavoriteFolder();
    final manager = LocalFavoritesManager();
    if (manager.comicExists(folder, comic.id, comic.comicType)) {
      manager.deleteComicWithId(folder, comic.id, comic.comicType);
      refreshLocalFavoriteState();
      update();
      App.rootContext.showMessage(
        message: "Removed from @folder".tlParams({'folder': folder}),
      );
      return;
    }
    manager.addComicWithMetadata(
      folder,
      _toFavoriteItem(),
      metadata: _buildUpdateMetadata(),
    );
    refreshLocalFavoriteState();
    update();
    App.rootContext.showMessage(
      message: "Added to @folder".tlParams({'folder': folder}),
    );
  }

  void share() {
    var text = comic.title;
    if (comic.url != null) {
      text += '\n${comic.url}';
    }
    Share.shareText(text);
  }

  /// read the comic
  ///
  /// [ep] the episode number, start from 1
  ///
  /// [page] the page number, start from 1
  ///
  /// [group] the chapter group number, start from 1
  void read([int? ep, int? page, int? group]) {
    App.rootContext
        .to(
          () => Reader(
            type: comic.comicType,
            cid: comic.id,
            name: comic.title,
            chapters: comic.chapters,
            initialChapter: ep,
            initialPage: page,
            initialChapterGroup: group,
            history: history ?? History.fromModel(model: comic, ep: 0, page: 0),
            author: comic.findAuthor() ?? '',
            tags: comic.plainTags,
          ),
        )
        .then((_) {
          onReadEnd();
        });
  }

  void continueRead() {
    var ep = history?.ep ?? 1;
    var page = history?.page ?? 1;
    var group = history?.group ?? 1;
    read(ep, page, group);
  }

  void onReadEnd();

  void download() async {
    final existingTask = LocalManager().findDownloadingTask(
      comic.id,
      comic.comicType,
    );
    if (existingTask != null) {
      if (comic.chapters != null &&
          existingTask is ImagesDownloadTask &&
          existingTask.chapters != null &&
          !existingTask.isCommitting) {
        final visible = ChapterVisibility.flat(
          comic.chapters!,
          hideDuplicates: appdata.settings['hideDuplicateChapters'] == true,
        );
        final downloaded = <int>[];
        final queued = <int>[];
        final localComic = LocalManager().find(comic.id, comic.comicType);
        final existingChapters = <String>{
          ...existingTask.chapters!,
          ...existingTask.plannedChapterIds,
        };
        for (var idx = 0; idx < visible.length; idx++) {
          final chapterId = comic.chapters!.ids.elementAt(visible[idx]);
          if (localComic != null &&
              localComic.downloadedChapters.contains(chapterId)) {
            downloaded.add(idx);
          } else if (existingChapters.contains(chapterId)) {
            queued.add(idx);
          }
        }
        List<int>? selected;
        await showSideBar(
          App.rootContext,
          SelectDownloadChapter(
            visible.map((i) => comic.chapters!.titles.elementAt(i)).toList(),
            (v) => selected = v.map((i) => visible[i]).toList(),
            downloaded,
            queuedEps: queued,
            isAppend: true,
          ),
        );
        if (selected == null || selected!.isEmpty) return;
        final selectedIds = selected!
            .map((i) => comic.chapters!.ids.elementAt(i))
            .toList();
        if (LocalManager().downloadingTasks.contains(existingTask) &&
            !existingTask.isCommitting) {
          final added = existingTask.appendChapters(
            selectedIds,
            comicDetails: comic,
          );
          if (added > 0) {
            LocalManager().scheduleDownloads();
            App.rootContext.showMessage(
              message: "Appended @a chapters".tlParams({'a': added}),
            );
          } else {
            App.rootContext.showMessage(message: "No new chapters selected".tl);
          }
          update();
          return;
        }
        // The original task finished while the selection sheet was open; start
        // a fresh download task for the remaining selected chapters.
        final latestLocal = LocalManager().find(comic.id, comic.comicType);
        final remainingIds = selectedIds
            .where(
              (id) =>
                  latestLocal == null ||
                  !latestLocal.downloadedChapters.contains(id),
            )
            .toList();
        if (remainingIds.isEmpty) {
          App.rootContext.showMessage(message: "No new chapters selected".tl);
          return;
        }
        var task = ImagesDownloadTask(
          source: comicSource,
          comicId: comic.id,
          comic: comic,
          chapters: remainingIds,
        );
        LocalManager().addTask(task);
        App.rootContext.showMessage(
          message: "Appended @a chapters".tlParams({'a': remainingIds.length}),
        );
        update();
        return;
      }
      App.rootContext.showMessage(message: "The comic is downloading".tl);
      return;
    }
    if (comic.chapters == null &&
        LocalManager().isDownloaded(comic.id, comic.comicType, 0)) {
      App.rootContext.showMessage(message: "The comic is downloaded".tl);
      return;
    }

    if (comicSource.archiveDownloader != null) {
      bool useNormalDownload = false;
      List<ArchiveInfo>? archives;
      int selected = -1;
      bool isLoading = false;
      bool isGettingLink = false;
      await showDialog(
        context: App.rootContext,
        builder: (context) {
          return StatefulBuilder(
            builder: (context, setState) {
              return ContentDialog(
                title: "Download".tl,
                content: RadioGroup<int>(
                  groupValue: selected,
                  onChanged: (v) {
                    setState(() {
                      selected = v ?? selected;
                    });
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RadioListTile<int>(value: -1, title: Text("Normal".tl)),
                      ExpansionTile(
                        title: Text("Archive".tl),
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.zero,
                        ),
                        collapsedShape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.zero,
                        ),
                        onExpansionChanged: (b) {
                          if (!isLoading && b && archives == null) {
                            isLoading = true;
                            comicSource.archiveDownloader!
                                .getArchives(comic.id)
                                .then((value) {
                                  if (value.success) {
                                    archives = value.data;
                                  } else {
                                    App.rootContext.showMessage(
                                      message: value.errorMessage!,
                                    );
                                  }
                                  setState(() {
                                    isLoading = false;
                                  });
                                });
                          }
                        },
                        children: [
                          if (archives == null)
                            const ListLoadingIndicator().toCenter()
                          else
                            for (int i = 0; i < archives!.length; i++)
                              RadioListTile<int>(
                                value: i,
                                title: Text(archives![i].title),
                                subtitle: Text(archives![i].description),
                              ),
                        ],
                      ),
                    ],
                  ),
                ),
                actions: [
                  Button.filled(
                    isLoading: isGettingLink,
                    onPressed: () async {
                      if (selected == -1) {
                        useNormalDownload = true;
                        context.pop();
                        return;
                      }
                      setState(() {
                        isGettingLink = true;
                      });
                      var res = await comicSource.archiveDownloader!
                          .getDownloadUrl(comic.id, archives![selected].id);
                      if (res.error) {
                        App.rootContext.showMessage(message: res.errorMessage!);
                        setState(() {
                          isGettingLink = false;
                        });
                      } else if (context.mounted) {
                        if (res.data.isNotEmpty) {
                          LocalManager().addTask(
                            ArchiveDownloadTask(res.data, comic),
                          );
                          App.rootContext.showMessage(
                            message: "Download started".tl,
                          );
                        }
                        context.pop();
                      }
                    },
                    child: Text("Confirm".tl),
                  ),
                ],
              );
            },
          );
        },
      );
      if (!useNormalDownload) {
        return;
      }
    }

    if (comic.chapters == null) {
      LocalManager().addTask(
        ImagesDownloadTask(
          source: comicSource,
          comicId: comic.id,
          comic: comic,
        ),
      );
    } else {
      List<int>? selected;
      var downloaded = <int>[];
      final visible = ChapterVisibility.flat(
        comic.chapters!,
        hideDuplicates: appdata.settings['hideDuplicateChapters'] == true,
      );
      var localComic = LocalManager().find(comic.id, comic.comicType);
      if (localComic != null) {
        for (final rawIndex in visible) {
          if (localComic.downloadedChapters.contains(
            comic.chapters!.ids.elementAt(rawIndex),
          )) {
            downloaded.add(visible.indexOf(rawIndex));
          }
        }
      }
      await showSideBar(
        App.rootContext,
        SelectDownloadChapter(
          visible.map((i) => comic.chapters!.titles.elementAt(i)).toList(),
          (v) => selected = v.map((i) => visible[i]).toList(),
          downloaded,
        ),
      );
      if (selected == null) return;
      LocalManager().addTask(
        ImagesDownloadTask(
          source: comicSource,
          comicId: comic.id,
          comic: comic,
          chapters: selected!.map((i) {
            return comic.chapters!.ids.elementAt(i);
          }).toList(),
        ),
      );
    }
    App.rootContext.showMessage(message: "Download started".tl);
    update();
  }

  void onTapTag(String tag, String namespace) {
    final target = isAuthorNamespace(namespace)
        ? authorTagTarget(comicSource, namespace, tag)
        : comicSource.handleClickTagEvent?.call(namespace, tag);
    final context = App.mainNavigatorKey?.currentContext ?? App.rootContext;
    target?.jump(context);
  }

  void showMoreActions() {
    var context = App.rootContext;
    showMenuX(context, Offset(context.width - 16, context.padding.top), [
      MenuEntry(
        icon: Icons.bookmarks_outlined,
        text: 'Select Favorite Folders'.tl,
        onClick: () => openFavPanel(autoSelectDefault: false),
      ),
      MenuEntry(
        icon: ReadLaterManager().contains(comic.id, comic.comicType)
            ? Icons.bookmark_remove_outlined
            : Icons.watch_later_outlined,
        text:
            (ReadLaterManager().contains(comic.id, comic.comicType)
                    ? 'Remove from read later'
                    : 'Read later')
                .tl,
        onClick: () {
          final added = !ReadLaterManager().contains(comic.id, comic.comicType);
          final snapshot = Comic(
            comic.title,
            comic.cover,
            comic.id,
            comic.subTitle,
            comic.plainTags,
            comic.description ?? '',
            comic.sourceKey,
            comic.maxPage,
            null,
          );
          if (added) {
            ReadLaterManager().add(snapshot);
          } else {
            ReadLaterManager().remove(comic.id, comic.comicType);
          }
          context.showMessage(
            message:
                (added ? 'Added to read later' : 'Removed from read later').tl,
          );
        },
      ),
      MenuEntry(
        icon: Icons.copy,
        text: "Copy Title".tl,
        onClick: () {
          Clipboard.setData(ClipboardData(text: comic.title));
          context.showMessage(message: "Copied".tl);
        },
      ),
      MenuEntry(
        icon: Icons.copy_rounded,
        text: "Copy ID".tl,
        onClick: () {
          Clipboard.setData(ClipboardData(text: comic.id));
          context.showMessage(message: "Copied".tl);
        },
      ),
      if (comic.url != null)
        MenuEntry(
          icon: Icons.link,
          text: "Copy URL".tl,
          onClick: () {
            Clipboard.setData(ClipboardData(text: comic.url!));
            context.showMessage(message: "Copied".tl);
          },
        ),
      if (comic.url != null)
        MenuEntry(
          icon: Icons.open_in_browser,
          text: "Open in Browser".tl,
          onClick: () {
            launchUrlString(comic.url!);
          },
        ),
    ]);
  }

  void showComments() {
    showSideBar(
      App.rootContext,
      CommentsPage(data: comic, source: comicSource),
    );
  }

  void starRating() {
    if (!comicSource.isLogged) {
      return;
    }
    var rating = 0.0;
    var isLoading = false;
    showDialog(
      context: App.rootContext,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => SimpleDialog(
          title: const Text("Rating"),
          alignment: Alignment.center,
          children: [
            SizedBox(
              height: 100,
              child: Center(
                child: SizedBox(
                  width: 210,
                  child: Column(
                    children: [
                      const SizedBox(height: 10),
                      RatingWidget(
                        padding: 2,
                        onRatingUpdate: (value) => rating = value,
                        value: 1,
                        selectable: true,
                        size: 40,
                      ),
                      const Spacer(),
                      Button.filled(
                        isLoading: isLoading,
                        onPressed: () {
                          setState(() {
                            isLoading = true;
                          });
                          comicSource.starRatingFunc!(comic.id, rating.round())
                              .then((value) {
                                if (value.success) {
                                  App.rootContext.showMessage(
                                    message: "Success".tl,
                                  );
                                  Navigator.of(dialogContext).pop();
                                } else {
                                  App.rootContext.showMessage(
                                    message: value.errorMessage!,
                                  );
                                  setState(() {
                                    isLoading = false;
                                  });
                                }
                              });
                        },
                        child: Text("Submit".tl),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
