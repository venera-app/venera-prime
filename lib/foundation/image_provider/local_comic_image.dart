import 'dart:async' show Future;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/foundation/local.dart';
import 'base_image_provider.dart';
import 'local_comic_image.dart' as image_provider;
import 'local_cover_cache.dart';

class LocalComicImageProvider
    extends BaseImageProvider<image_provider.LocalComicImageProvider> {
  /// Image provider for normal image.
  ///
  /// [url] is the url of the image. Local file path is also supported.
  const LocalComicImageProvider(this.comic);

  final LocalComic comic;

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    final data = await readLocalComicCover(
      comic,
      allowDirectoryFallback: true,
      checkStop: checkStop,
    );
    if (data == null) {
      throw "Error: Cover not found.";
    }
    return data;
  }

  @override
  Future<LocalComicImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key => "local${comic.id}${comic.comicType.value}";

  @override
  String get diskCacheKey => localComicCoverCacheKey(comic);
}
