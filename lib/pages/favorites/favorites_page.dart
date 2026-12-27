import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_reorderable_grid_view/widgets/reorderable_builder.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/background_tasks.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/consts.dart';
import 'package:venera/foundation/favorite_settings.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/favorite_folder_title_action.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/init.dart';
import 'package:venera/network/cache.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/opencc.dart';
import 'package:venera/utils/tags_translation.dart';
import 'package:venera/utils/translations.dart';

part 'favorite_actions.dart';
part 'favorites_overview.dart';
part 'side_bar.dart';
part 'local_favorites_page.dart';
part 'network_favorites_page.dart';

const _kLeftBarWidth = 256.0;

const _kTwoPanelChangeWidth = 720.0;

class FavoritesPage extends StatefulWidget {
  const FavoritesPage({super.key, this.initialLocalFolder});

  final String? initialLocalFolder;

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  String? folder;

  bool isNetwork = false;

  bool _openLocalSearch = false;

  FolderList? folderList;

  // Home shortcuts are pushed routes, not the persistent Favorites tab.
  bool get isFolderShortcut => widget.initialLocalFolder != null;

  Widget buildLeading(BuildContext context) {
    if (isFolderShortcut) {
      return IconButton(
        tooltip: 'Back'.tl,
        icon: const Icon(Icons.arrow_back),
        onPressed: () => Navigator.maybePop(context),
      );
    }
    return context.width <= _kTwoPanelChangeWidth
        ? IconButton(
            tooltip: 'Folders'.tl,
            icon: const Icon(Icons.menu),
            color: context.colorScheme.primary,
            onPressed: showFolderSelector,
          )
        : const SizedBox();
  }

  void setFolder(bool isNetwork, String? folder) {
    setState(() {
      this.isNetwork = isNetwork;
      this.folder = folder;
      _openLocalSearch = false;
    });
    _saveFolderSelection(isNetwork, folder);
  }

  void searchLocalFavorites() {
    setState(() {
      isNetwork = false;
      folder = _localAllFolderLabel;
      _openLocalSearch = true;
    });
    _saveFolderSelection(false, _localAllFolderLabel);
  }

  VoidCallback? folderTitleTapAction(BuildContext context) {
    final action = FavoriteFolderTitleAction.fromStorage(
      appdata.settings['favoriteFolderTitleAction'],
    );
    if (action == FavoriteFolderTitleAction.returnToOverview) {
      return () => setFolder(false, null);
    }
    return context.width < _kTwoPanelChangeWidth ? showFolderSelector : null;
  }

  void _saveFolderSelection(bool isNetwork, String? folder) {
    folderList?.update();
    appdata.implicitData['favoriteFolder'] = {
      'name': folder,
      'isNetwork': isNetwork,
    };
    appdata.writeImplicitData();
  }

  void _onComicSourcesChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void initState() {
    var data = appdata.implicitData['favoriteFolder'];
    if (data != null) {
      folder = data['name'];
      isNetwork = data['isNetwork'] ?? false;
    }
    if (widget.initialLocalFolder != null) {
      folder = widget.initialLocalFolder;
      isNetwork = false;
    }
    if (folder != null
        && !isNetwork
        && !LocalFavoritesManager().existsFolder(folder!)) {
      folder = null;
    }
    ComicSourceManager().addListener(_onComicSourcesChanged);
    super.initState();
  }

  @override
  void dispose() {
    ComicSourceManager().removeListener(_onComicSourcesChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = IconTheme(
      data: IconThemeData(color: Theme.of(context).colorScheme.secondary),
      child: Stack(
        children: [
          AnimatedPositioned(
            left: context.width <= _kTwoPanelChangeWidth ? -_kLeftBarWidth : 0,
            top: 0,
            bottom: 0,
            duration: const Duration(milliseconds: 200),
            child: (const _LeftBar()).fixWidth(_kLeftBarWidth),
          ),
          Positioned(
            top: 0,
            left: context.width <= _kTwoPanelChangeWidth ? 0 : _kLeftBarWidth,
            right: 0,
            bottom: 0,
            child: buildBody(),
          ),
        ],
      ),
    );
    final handlesNetworkBack = !isFolderShortcut && folder != null && isNetwork;
    return PopScope(
      canPop: !handlesNetworkBack,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && handlesNetworkBack) {
          setFolder(false, null);
        }
      },
      child: body,
    );
  }

  void showFolderSelector() {
    Navigator.of(App.rootContext).push(PageRouteBuilder(
      barrierDismissible: true,
      fullscreenDialog: true,
      opaque: false,
      barrierColor: Colors.black.toOpacity(0.36),
      pageBuilder: (context, animation, secondary) {
        return Align(
          alignment: Alignment.centerLeft,
          child: Material(
            child: SizedBox(
              width: min(300, context.width - 16),
              child: _LeftBar(
                withAppbar: true,
                favPage: this,
                onSelected: () {
                  context.pop();
                },
              ),
            ),
          ),
        );
      },
      transitionsBuilder: (context, animation, secondary, child) {
        var offset =
            Tween<Offset>(begin: const Offset(-1, 0), end: const Offset(0, 0));
        return SlideTransition(
          position: offset.animate(CurvedAnimation(
            parent: animation,
            curve: Curves.fastOutSlowIn,
          )),
          child: child,
        );
      },
    ));
  }

  Widget buildBody() {
    if (folder == null) {
      return _FavoritesOverview(
        onShowFolders: showFolderSelector,
        onOpenLocalSearch: searchLocalFavorites,
      );
    }
    if (!isNetwork) {
      return _LocalFavoritesPage(
        folder: folder!,
        initialSearch: _openLocalSearch,
        key: PageStorageKey(
          "local_${folder}_${_openLocalSearch ? 'search' : 'browse'}",
        ),
      );
    } else {
      var favoriteData = getFavoriteDataOrNull(folder!);
      if (favoriteData == null) {
        if (ComicSourceManager().isInitializing) {
          return const Material(
            child: DelayedProgressIndicator(),
          );
        }
        if (ComicSourceManager().hasInitializationError) {
          return NetworkError(
            message: "${'Initialize comic sources'.tl}: ${'Failed'.tl}",
            retry: () {
              unawaited(
                ensureComicSourcesInitialized().catchError((
                  Object error,
                  StackTrace stack,
                ) {
                  Log.error('Favorites', error, stack);
                }),
              );
            },
            withAppbar: false,
          );
        }
        folder = null;
        isNetwork = false;
        return buildBody();
      } else {
        return NetworkFavoritePage(favoriteData,
            key: PageStorageKey("network_$folder"));
      }
    }
  }
}

abstract interface class FolderList {
  void update();

  void updateFolders();
}
