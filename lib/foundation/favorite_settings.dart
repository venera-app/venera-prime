import 'appdata.dart';

enum FavoriteButtonAction {
  openPanelWithDefault('openPanelWithDefault'),
  direct('direct'),
  openPanel('openPanel');

  const FavoriteButtonAction(this.storageValue);

  static const settingKey = 'favoriteButtonAction';

  final String storageValue;

  static FavoriteButtonAction fromStorage(Object? raw) {
    return values.firstWhere(
      (value) => value.storageValue == raw,
      orElse: () => openPanelWithDefault,
    );
  }
}

enum NewChapterBadgeMode {
  followOnly('followOnly'),
  all('all'),
  off('off');

  const NewChapterBadgeMode(this.storageValue);

  static const settingKey = 'newChapterBadgeMode';

  final String storageValue;

  static NewChapterBadgeMode fromStorage(Object? raw) {
    return values.firstWhere(
      (value) => value.storageValue == raw,
      orElse: () => followOnly,
    );
  }
}

class FavoriteUpdateMetadata {
  const FavoriteUpdateMetadata({
    this.updateTime,
    this.chapterIds,
    this.latestChapterName,
  });

  final String? updateTime;
  final List<String>? chapterIds;
  final String? latestChapterName;

  bool get isEmpty =>
      updateTime == null && chapterIds == null && latestChapterName == null;
}

abstract final class FavoriteSettings {
  static const defaultFolderKey = 'defaultFavoriteFolder';
  static const legacyQuickFavoriteKey = 'quickFavorite';
  static const followFolderKey = 'followUpdatesFolder';
  static const followDisabledKey = 'followUpdatesDisabled';

  static String? get defaultFolder {
    final primary = appdata.settings[defaultFolderKey];
    if (primary is String && primary.isNotEmpty) return primary;
    final legacy = appdata.settings[legacyQuickFavoriteKey];
    if (legacy is String && legacy.isNotEmpty) return legacy;
    return null;
  }

  static void setDefaultFolder(String? folder) {
    appdata.settings[defaultFolderKey] = folder;
    appdata.settings[legacyQuickFavoriteKey] = folder;
  }

  static String? get followFolder {
    final value = appdata.settings[followFolderKey];
    return value is String && value.isNotEmpty ? value : null;
  }

  static void setFollowFolder(String? folder) {
    appdata.settings[followFolderKey] = folder;
  }

  static bool get followDisabled => appdata.settings[followDisabledKey] == true;

  static void setFollowDisabled(bool disabled) {
    appdata.settings[followDisabledKey] = disabled;
  }

  static FavoriteButtonAction get buttonAction =>
      FavoriteButtonAction.fromStorage(
        appdata.settings[FavoriteButtonAction.settingKey],
      );

  static NewChapterBadgeMode get newChapterBadgeMode =>
      NewChapterBadgeMode.fromStorage(
        appdata.settings[NewChapterBadgeMode.settingKey],
      );

  /// Normalizes favorite-related settings in place and returns whether any
  /// field changed.
  static bool normalize(Map<String, dynamic> settings) {
    var changed = false;

    final primary = settings[defaultFolderKey];
    final legacy = settings[legacyQuickFavoriteKey];
    if ((primary is! String || primary.isEmpty) &&
        legacy is String &&
        legacy.isNotEmpty) {
      settings[defaultFolderKey] = legacy;
      changed = true;
    }

    final normalizedAction = FavoriteButtonAction.fromStorage(
      settings[FavoriteButtonAction.settingKey],
    ).storageValue;
    if (settings[FavoriteButtonAction.settingKey] != normalizedAction) {
      settings[FavoriteButtonAction.settingKey] = normalizedAction;
      changed = true;
    }

    final normalizedBadge = NewChapterBadgeMode.fromStorage(
      settings[NewChapterBadgeMode.settingKey],
    ).storageValue;
    if (settings[NewChapterBadgeMode.settingKey] != normalizedBadge) {
      settings[NewChapterBadgeMode.settingKey] = normalizedBadge;
      changed = true;
    }

    if (settings[followDisabledKey] is! bool) {
      settings[followDisabledKey] = false;
      changed = true;
    }

    return changed;
  }
}
