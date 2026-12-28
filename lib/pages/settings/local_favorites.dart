part of 'settings_page.dart';

class LocalFavoritesSettings extends StatefulWidget {
  const LocalFavoritesSettings({super.key});

  @override
  State<LocalFavoritesSettings> createState() => _LocalFavoritesSettingsState();
}

class _LocalFavoritesSettingsState extends State<LocalFavoritesSettings> {
  bool _isRemovingInvalid = false;

  @override
  Widget build(BuildContext context) {
    return SmoothCustomScrollView(
      cacheExtent: SettingsSearchScope.cacheExtentOf(context),
      slivers: [
        SliverAppbar(title: Text("Local Favorites".tl)),
        _SwitchSetting(
          title: "Show local favorites before network favorites".tl,
          settingKey: "localFavoritesFirst",
        ).toSliver(),
        _SwitchSetting(
          title: "Auto close favorite panel after operation".tl,
          settingKey: "autoCloseFavoritePanel",
        ).toSliver(),
        SelectSetting(
          title: "Tap favorite folder name".tl,
          settingKey: "favoriteFolderTitleAction",
          optionTranslation: {
            "openSidebar": "Open folder sidebar".tl,
            "returnToOverview": "Return to favorites overview".tl,
          },
        ).toSliver(),
        SelectSetting(
          title: "Add new favorite to".tl,
          settingKey: "newFavoriteAddTo",
          optionTranslation: {
            "start": "Start".tl,
            "end": "End".tl,
          },
        ).toSliver(),
        SelectSetting(
          title: "Move favorite after reading".tl,
          settingKey: "moveFavoriteAfterRead",
          optionTranslation: {
            "none": "None".tl,
            "end": "End".tl,
            "start": "Start".tl,
          },
        ).toSliver(),
        SelectSetting(
          title: "Favorite button action".tl,
          settingKey: FavoriteButtonAction.settingKey,
          optionTranslation: {
            FavoriteButtonAction.openPanelWithDefault.storageValue:
                "Open panel (pre-select default)".tl,
            FavoriteButtonAction.direct.storageValue: "Direct favorite".tl,
            FavoriteButtonAction.openPanel.storageValue: "Open all folders".tl,
          },
        ).toSliver(),
        ListenableBuilder(
          listenable: appdata.settings,
          builder: (context, _) {
            final folders = LocalFavoritesManager().folderNames;
            final current = FavoriteSettings.defaultFolder;
            return ListTile(
              title: Row(
                children: [
                  Flexible(
                    child: HighlightedText(text: "Default favorite folder".tl),
                  ),
                  const SizedBox(width: 4),
                  Button.icon(
                    size: 18,
                    icon: const Icon(Icons.help_outline),
                    onPressed: () {
                      showDialog(
                        context: context,
                        builder: (context) {
                          return ContentDialog(
                            title: "Help".tl,
                            content: Text(
                              "Folder used when favoriting directly or pre-selected in the favorite panel"
                                  .tl,
                            ).paddingHorizontal(16).fixWidth(double.infinity),
                            actions: [
                              Button.filled(
                                onPressed: context.pop,
                                child: Text("OK".tl),
                              ),
                            ],
                          );
                        },
                      );
                    },
                  ),
                ],
              ),
              trailing: Select(
                current: current != null && folders.contains(current)
                    ? current
                    : null,
                values: folders,
                minWidth: 64,
                onTap: (index) {
                  final selected = folders[index];
                  if (selected == current) return;
                  FavoriteSettings.setDefaultFolder(selected);
                  unawaited(appdata.saveData());
                },
              ),
            );
          },
        ).toSliver(),
        ListenableBuilder(
          listenable: appdata.settings,
          builder: (context, _) {
            final folders = LocalFavoritesManager().folderNames;
            final current = FavoriteSettings.followFolder;
            return ListTile(
              title: HighlightedText(text: "Follow updates folder".tl),
              trailing: Select(
                current: current != null && folders.contains(current)
                    ? current
                    : null,
                values: folders,
                minWidth: 64,
                onTap: (index) {
                  final selected = folders[index];
                  if (selected == current) return;
                  final task = FollowUpdatesService.selectFolder(selected);
                  unawaited(showBackgroundTask(context, task));
                },
              ),
            );
          },
        ).toSliver(),
        SelectSetting(
          title: "Latest chapter NEW! badge".tl,
          settingKey: NewChapterBadgeMode.settingKey,
          optionTranslation: {
            NewChapterBadgeMode.followOnly.storageValue:
                "Follow updates only".tl,
            NewChapterBadgeMode.all.storageValue: "All comics".tl,
            NewChapterBadgeMode.off.storageValue: "Off".tl,
          },
        ).toSliver(),
        SelectSetting(
          title: "Click favorite".tl,
          settingKey: "onClickFavorite",
          optionTranslation: {
            "viewDetail": "View Detail".tl,
            "read": "Read".tl,
          },
        ).toSliver(),
        _CallbackSetting(
          title: "Delete all unavailable local favorite items".tl,
          callback: () async {
            if (_isRemovingInvalid) return;
            final sourceManager = ComicSourceManager();
            _isRemovingInvalid = true;
            final initialMessage =
                (!sourceManager.isReady || sourceManager.isInitializing)
                    ? 'Loading comic sources'.tl
                    : 'Delete all unavailable local favorite items'.tl;
            final controller = showLoadingDialog(
              context,
              allowCancel: false,
              allowBackground: true,
              message: initialMessage,
            );
            try {
              final count = await LocalFavoritesManager().removeInvalid();
              if (!sourceManager.isReady ||
                  sourceManager.hasInitializationError) {
                final errorMessage =
                    "${'Initialize comic sources'.tl}: ${'Failed'.tl}";
                controller.fail(errorMessage);
                if (context.mounted) {
                  context.showMessage(message: errorMessage);
                }
                return;
              }
              final message = "Deleted @a favorite items".tlParams({'a': count});
              controller.setMessage(message);
              if (context.mounted) context.showMessage(message: message);
            } catch (error) {
              controller.fail(error);
              if (context.mounted) context.showMessage(message: formatUserError(error));
            } finally {
              _isRemovingInvalid = false;
              controller.close();
            }
          },
          actionTitle: 'Delete'.tl,
        ).toSliver(),
      ],
    );
  }
}
