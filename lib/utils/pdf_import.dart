import 'dart:convert' show ascii;
import 'dart:ffi' as ffi;
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium_bindings;
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/utils/file_type.dart' show pdfMagicBytes;
import 'package:venera/utils/io.dart';

typedef PdfImportProgressCallback = void Function(
  int currentPage,
  int totalPages,
);

/// Thrown when the caller cancels an in-progress PDF import.
class PdfImportCancelledException implements Exception {
  const PdfImportCancelledException();

  @override
  String toString() => 'PDF import cancelled';
}

/// Thrown when a PDF requires a password and none was supplied (e.g. batch import).
class PdfPasswordRequiredException implements Exception {
  const PdfPasswordRequiredException(this.fileName);

  final String fileName;

  @override
  String toString() => trUserError(
    'Password required for @name. Please import it individually to enter the password.',
    {'name': fileName},
  );
}

/// User-facing error raised by [PdfImport] with an already-translated message.
///
/// Deliberately does not extend [FormatException] so `formatUserError` preserves
/// the specific message instead of replacing it with a generic format error.
class PdfImportException implements Exception {
  const PdfImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Converts a PDF file into a managed local image directory (Route A).
abstract final class PdfImport {
  static const int maxPdfBytes = 1024 * 1024 * 1024;
  static const int maxPages = 2000;
  static const int maxRenderPixels = 4096 * 4096;
  static const int maxNativeEncodePixels = 8000000;
  static const double defaultTargetDpi = 200.0;
  static const int defaultJpegQuality = 92;
  static const double embeddedCoverageThreshold = 0.95;
  static const int maxRawJpegBytes = 64 * 1024 * 1024;
  static const MethodChannel _imageEncodeChannel = MethodChannel(
    'venera/image_encode',
  );

  static bool _initialized = false;
  static pdfium_bindings.PDFium? _cachedPdfium;
  static String? _cachedPdfiumPath;

  static pdfium_bindings.PDFium _getPdfium(String? modulePath) {
    if (_cachedPdfium != null && _cachedPdfiumPath == modulePath) {
      return _cachedPdfium!;
    }
    final instance = pdfium_bindings.getPdfium(modulePath: modulePath);
    _cachedPdfium = instance;
    _cachedPdfiumPath = modulePath;
    return instance;
  }

  /// Validates that raw stream bytes begin with JPEG SOI (`FF D8 FF`) and end
  /// with EOI (`FF D9`), ignoring trailing ASCII whitespace.
  @visibleForTesting
  static bool isValidJpegStream(Uint8List bytes) {
    if (bytes.length < 4) return false;
    if (bytes[0] != 0xFF || bytes[1] != 0xD8 || bytes[2] != 0xFF) return false;
    var end = bytes.length;
    while (end > 2) {
      final b = bytes[end - 1];
      if (b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 || b == 0x00) {
        end--;
      } else {
        break;
      }
    }
    return end >= 4 && bytes[end - 2] == 0xFF && bytes[end - 1] == 0xD9;
  }

  /// Returns true when [header] begins with the `%PDF-` magic signature.
  static bool isPdfHeader(List<int> header) {
    if (header.length < pdfMagicBytes.length) return false;
    for (var i = 0; i < pdfMagicBytes.length; i++) {
      if (header[i] != pdfMagicBytes[i]) return false;
    }
    return true;
  }

  /// Formats a 1-based page file name with zero padding (minimum 3 digits).
  static String formatPageFileName(
    int index,
    int totalPages, {
    String ext = 'jpg',
  }) {
    final width = max(3, totalPages.toString().length);
    return '${index.toString().padLeft(width, '0')}.$ext';
  }

  /// Computes a rasterization target size in pixels while enforcing [maxPixels].
  static ({int width, int height}) computeRenderSize(
    double pageWidth,
    double pageHeight, {
    double targetDpi = defaultTargetDpi,
    int maxPixels = maxRenderPixels,
  }) {
    if (pageWidth <= 0 ||
        pageHeight <= 0 ||
        !pageWidth.isFinite ||
        !pageHeight.isFinite) {
      throw PdfImportException(trUserError('PDF page has invalid dimensions.'));
    }
    final scale = targetDpi / 72.0;
    var width = pageWidth * scale;
    var height = pageHeight * scale;
    final pixels = width * height;
    if (pixels > maxPixels) {
      final clampRatio = sqrt(maxPixels / pixels);
      width *= clampRatio;
      height *= clampRatio;
      return (
        width: max(1, width.floor()),
        height: max(1, height.floor()),
      );
    }
    return (
      width: max(1, width.round()),
      height: max(1, height.round()),
    );
  }

  /// Validates PDF file byte size and page count limits.
  @visibleForTesting
  static void validatePdfLimits({
    required int fileLength,
    required int pageCount,
    int maxBytes = maxPdfBytes,
    int maxPageCount = maxPages,
  }) {
    if (fileLength <= 0) {
      throw PdfImportException(trUserError('PDF file is empty.'));
    }
    if (fileLength > maxBytes) {
      throw PdfImportException(trUserError('PDF file is too large.'));
    }
    if (pageCount <= 0) {
      throw PdfImportException(trUserError('PDF file contains no pages.'));
    }
    if (pageCount > maxPageCount) {
      throw PdfImportException(
        trUserError(
          'PDF contains too many pages (@count > @max).',
          {'count': pageCount, 'max': maxPageCount},
        ),
      );
    }
  }

  /// Returns true when a page is safe to extract directly via
  /// [PdfPage.loadImages] instead of full-page rasterization.
  static bool shouldUseEmbeddedImage({
    required int imageCount,
    required PdfPageRotation rotation,
    required double pageWidth,
    required double pageHeight,
    required PdfRect? clippedBounds,
    required int imageWidth,
    required int imageHeight,
    int maxPixels = maxRenderPixels,
  }) {
    if (imageCount != 1) return false;
    if (rotation != PdfPageRotation.none) return false;
    if (clippedBounds == null || clippedBounds.isEmpty) return false;
    if (imageWidth <= 0 || imageHeight <= 0) return false;
    if (imageWidth > maxPixels ~/ imageHeight) return false;
    final pageArea = pageWidth * pageHeight;
    if (pageArea <= 0 || !pageArea.isFinite) return false;
    final visibleArea = clippedBounds.width * clippedBounds.height;
    return visibleArea / pageArea >= embeddedCoverageThreshold;
  }

  /// Checks whether the first 5 bytes of a local file match `%PDF-`.
  static Future<bool> hasValidPdfHeader(File file) async {
    final header = <int>[];
    await for (final chunk in file.openRead(0, pdfMagicBytes.length)) {
      header.addAll(chunk);
      if (header.length >= pdfMagicBytes.length) break;
    }
    return isPdfHeader(header);
  }

  static Future<void> _ensureInitialized() async {
    if (_initialized) return;
    await pdfrxInitialize(tmpPath: App.cachePath);
    _initialized = true;
  }

  @visibleForTesting
  static Uint8List encodePixelsToJpegForTest({
    required Uint8List pixels,
    required int width,
    required int height,
    required PdfPixelFormat format,
    int maxPixels = maxRenderPixels,
    int quality = defaultJpegQuality,
  }) => _encodePixelsToJpeg(
    pixels: pixels,
    width: width,
    height: height,
    format: format,
    maxPixels: maxPixels,
    quality: quality,
  );

  static Uint8List _encodePixelsToJpeg({
    required Uint8List pixels,
    required int width,
    required int height,
    required PdfPixelFormat format,
    int maxPixels = maxRenderPixels,
    int quality = defaultJpegQuality,
  }) {
    img.Image image;
    switch (format) {
      case PdfPixelFormat.gray:
        image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: pixels.buffer,
          bytesOffset: pixels.offsetInBytes,
          numChannels: 1,
        );
      case PdfPixelFormat.bgr:
        image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: pixels.buffer,
          bytesOffset: pixels.offsetInBytes,
          numChannels: 3,
          order: img.ChannelOrder.bgr,
        );
      case PdfPixelFormat.bgrx:
        final count = width * height;
        final rgb = Uint8List(count * 3);
        for (var i = 0, s = 0, d = 0; i < count; i++, s += 4, d += 3) {
          rgb[d] = pixels[s + 2];
          rgb[d + 1] = pixels[s + 1];
          rgb[d + 2] = pixels[s];
        }
        image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: rgb.buffer,
          numChannels: 3,
          order: img.ChannelOrder.rgb,
        );
      case PdfPixelFormat.bgra:
        // Composite straight-alpha BGRA onto white before JPEG encoding.
        final count = width * height;
        final rgb = Uint8List(count * 3);
        for (var i = 0, s = 0, d = 0; i < count; i++, s += 4, d += 3) {
          final a = pixels[s + 3];
          if (a == 255) {
            rgb[d] = pixels[s + 2];
            rgb[d + 1] = pixels[s + 1];
            rgb[d + 2] = pixels[s];
          } else if (a == 0) {
            rgb[d] = 255;
            rgb[d + 1] = 255;
            rgb[d + 2] = 255;
          } else {
            final inv = 255 - a;
            rgb[d] = ((pixels[s + 2] * a + 255 * inv) + 127) ~/ 255;
            rgb[d + 1] = ((pixels[s + 1] * a + 255 * inv) + 127) ~/ 255;
            rgb[d + 2] = ((pixels[s] * a + 255 * inv) + 127) ~/ 255;
          }
        }
        image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: rgb.buffer,
          numChannels: 3,
          order: img.ChannelOrder.rgb,
        );
      case PdfPixelFormat.bgraPremul:
        // Premultiplied alpha composited over white: out = c + (255 - a).
        final count = width * height;
        final rgb = Uint8List(count * 3);
        for (var i = 0, s = 0, d = 0; i < count; i++, s += 4, d += 3) {
          final inv = 255 - pixels[s + 3];
          rgb[d] = (pixels[s + 2] + inv).clamp(0, 255);
          rgb[d + 1] = (pixels[s + 1] + inv).clamp(0, 255);
          rgb[d + 2] = (pixels[s] + inv).clamp(0, 255);
        }
        image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: rgb.buffer,
          numChannels: 3,
          order: img.ChannelOrder.rgb,
        );
    }

    if (width * height > maxPixels) {
      final ratio = sqrt(maxPixels / (width * height));
      image = img.copyResize(
        image,
        width: max(1, (width * ratio).round()),
        height: max(1, (height * ratio).round()),
        interpolation: img.Interpolation.linear,
      );
    }

    return img.encodeJpg(
      image,
      quality: quality,
      chroma: img.JpegChroma.yuv420,
    );
  }

  static Future<Uint8List> _encodeInIsolate({
    required Uint8List pixels,
    required int width,
    required int height,
    required PdfPixelFormat format,
    int maxPixels = maxRenderPixels,
    int quality = defaultJpegQuality,
  }) {
    return Isolate.run(
      () => _encodePixelsToJpeg(
        pixels: pixels,
        width: width,
        height: height,
        format: format,
        maxPixels: maxPixels,
        quality: quality,
      ),
    );
  }

  static Future<Uint8List> _encodePixelsFast({
    required Uint8List pixels,
    required int width,
    required int height,
    required PdfPixelFormat format,
    int maxPixels = maxRenderPixels,
    int quality = defaultJpegQuality,
  }) async {
    if (App.isAndroid &&
        width > 0 &&
        height > 0 &&
        width <= maxPixels ~/ height &&
        width <= maxNativeEncodePixels ~/ height) {
      try {
        final encoded = await _imageEncodeChannel.invokeMethod<Uint8List>(
          'encodeJpeg',
          {
            'pixels': pixels,
            'width': width,
            'height': height,
            'format': format.name,
            'quality': quality,
          },
        );
        if (encoded != null && encoded.isNotEmpty) {
          return encoded;
        }
      } catch (_) {
        // Fall back to pure-Dart encoder if the platform channel is unavailable.
      }
    }
    return _encodeInIsolate(
      pixels: pixels,
      width: width,
      height: height,
      format: format,
      maxPixels: maxPixels,
      quality: quality,
    );
  }

  /// Extracts untouched raw JPEG bytes when [page] contains exactly one
  /// upright, full-page DeviceGray/DeviceRGB `DCTDecode` image object.
  @visibleForTesting
  static Future<Uint8List?> tryExtractRawJpegForTest(
    PdfDocument document,
    PdfPage page,
  ) async => (await _inspectSingleImagePage(document, page)).rawJpeg;

  /// Inspects whether [page] consists solely of one unclipped, opaque,
  /// annotation-free image object, and extracts untouched `DCTDecode` JPEG
  /// bytes when eligible.
  static Future<({bool isSinglePlainImage, Uint8List? rawJpeg})>
      _inspectSingleImagePage(
    PdfDocument document,
    PdfPage page,
  ) async {
    const fallback = (isSinglePlainImage: false, rawJpeg: null);
    if (page.rotation != PdfPageRotation.none) return fallback;
    final pageWidth = page.width;
    final pageHeight = page.height;
    final pageArea = pageWidth * pageHeight;
    if (pageArea <= 0 || !pageArea.isFinite) return fallback;
    final pageIndex = page.pageNumber - 1;
    final modulePath = Pdfrx.pdfiumModulePath;

    try {
      return await document
          .useNativeDocumentHandle<({bool isSinglePlainImage, Uint8List? rawJpeg})>(
        (docAddress) {
          final pdfium = _getPdfium(modulePath);
          final nativeDoc = pdfium_bindings.FPDF_DOCUMENT.fromAddress(docAddress);
          final nativePage = pdfium.FPDF_LoadPage(nativeDoc, pageIndex);
          if (nativePage == ffi.nullptr) return fallback;
          try {
            if (pdfium.FPDFPage_GetAnnotCount(nativePage) != 0) return fallback;
            if (pdfium.FPDFPage_HasTransparency(nativePage) != 0) {
              return fallback;
            }
            if (pdfium.FPDFPage_CountObjects(nativePage) != 1) return fallback;
            final obj = pdfium.FPDFPage_GetObject(nativePage, 0);
            if (obj == ffi.nullptr) return fallback;
            if (pdfium.FPDFPageObj_GetType(obj) !=
                pdfium_bindings.FPDF_PAGEOBJ_IMAGE) {
              return fallback;
            }
            final clipPath = pdfium.FPDFPageObj_GetClipPath(obj);
            if (clipPath != ffi.nullptr &&
                pdfium.FPDFClipPath_CountPaths(clipPath) > 0) {
              return fallback;
            }
            const plainImage = (isSinglePlainImage: true, rawJpeg: null);
            if (pdfium.FPDFImageObj_GetImageFilterCount(obj) != 1) {
              return plainImage;
            }

            final filterLen = pdfium.FPDFImageObj_GetImageFilter(
              obj,
              0,
              ffi.nullptr,
              0,
            );
            if (filterLen <= 0 || filterLen > 64) return plainImage;
            final filterBuf = calloc<ffi.Uint8>(filterLen);
            final String filterName;
            try {
              final readLen = pdfium.FPDFImageObj_GetImageFilter(
                obj,
                0,
                filterBuf.cast(),
                filterLen,
              );
              if (readLen <= 0) return plainImage;
              final rawFilter = filterBuf.asTypedList(readLen);
              final nul = rawFilter.indexOf(0);
              final end = nul >= 0 ? nul : rawFilter.length;
              filterName =
                  ascii.decode(rawFilter.sublist(0, end), allowInvalid: true);
            } finally {
              calloc.free(filterBuf);
            }
            if (filterName != 'DCTDecode') return plainImage;

            final meta = calloc<pdfium_bindings.FPDF_IMAGEOBJ_METADATA>();
            final pageBox = calloc<pdfium_bindings.FS_RECTF>();
            final left = calloc<ffi.Float>();
            final bottom = calloc<ffi.Float>();
            final right = calloc<ffi.Float>();
            final top = calloc<ffi.Float>();
            final matrix = calloc<pdfium_bindings.FS_MATRIX>();
            try {
              if (pdfium.FPDFImageObj_GetImageMetadata(obj, nativePage, meta) ==
                  0) {
                return plainImage;
              }
              final cs = meta.ref.colorspace;
              if (cs != pdfium_bindings.FPDF_COLORSPACE_DEVICEGRAY &&
                  cs != pdfium_bindings.FPDF_COLORSPACE_DEVICERGB) {
                return plainImage;
              }
              if (meta.ref.width <= 0 || meta.ref.height <= 0) {
                return plainImage;
              }
              if (meta.ref.width > maxRenderPixels ~/ meta.ref.height) {
                return plainImage;
              }
              if (pdfium.FPDFPageObj_GetMatrix(obj, matrix) == 0) {
                return plainImage;
              }
              if (matrix.ref.a <= 0 ||
                  matrix.ref.d <= 0 ||
                  matrix.ref.b.abs() > 1e-4 ||
                  matrix.ref.c.abs() > 1e-4) {
                return plainImage;
              }
              if (pdfium.FPDF_GetPageBoundingBox(nativePage, pageBox) == 0) {
                return plainImage;
              }
              final boxLeft = pageBox.ref.left;
              final boxRight = pageBox.ref.right;
              final boxBottom = pageBox.ref.bottom;
              final boxTop = pageBox.ref.top;
              final boxArea = (boxRight - boxLeft) * (boxTop - boxBottom);
              if (boxArea <= 0 || !boxArea.isFinite) return plainImage;
              if (pdfium.FPDFPageObj_GetBounds(obj, left, bottom, right, top) ==
                  0) {
                return plainImage;
              }
              if (left.value < boxLeft - 2 ||
                  bottom.value < boxBottom - 2 ||
                  right.value > boxRight + 2 ||
                  top.value > boxTop + 2) {
                return plainImage;
              }
              final visibleW = right.value - left.value;
              final visibleH = top.value - bottom.value;
              if (visibleW <= 0 || visibleH <= 0) return plainImage;
              if ((visibleW * visibleH) / boxArea < embeddedCoverageThreshold) {
                return plainImage;
              }
            } finally {
              calloc.free(meta);
              calloc.free(pageBox);
              calloc.free(left);
              calloc.free(bottom);
              calloc.free(right);
              calloc.free(top);
              calloc.free(matrix);
            }

            final rawLen = pdfium.FPDFImageObj_GetImageDataRaw(
              obj,
              ffi.nullptr,
              0,
            );
            if (rawLen < 4 || rawLen > maxRawJpegBytes) return plainImage;
            final rawBuf = calloc<ffi.Uint8>(rawLen);
            try {
              final actual = pdfium.FPDFImageObj_GetImageDataRaw(
                obj,
                rawBuf.cast(),
                rawLen,
              );
              if (actual < 4 || actual > rawLen) return plainImage;
              final view = rawBuf.asTypedList(actual);
              if (!isValidJpegStream(view)) return plainImage;
              return (
                isSinglePlainImage: true,
                rawJpeg: Uint8List.fromList(view),
              );
            } finally {
              calloc.free(rawBuf);
            }
          } finally {
            pdfium.FPDF_ClosePage(nativePage);
          }
        },
      );
    } catch (_) {
      return fallback;
    }
  }

  static Future<Uint8List> _convertPageToJpeg(
    PdfDocument document,
    PdfPage page,
  ) async {
    // Fast path: lossless zero-reencode pass-through for comic JPEG scans,
    // and overlay safety check before falling back to loadImages().
    final inspection = await _inspectSingleImagePage(document, page);
    if (inspection.rawJpeg != null) return inspection.rawJpeg!;

    if (inspection.isSinglePlainImage) {
      try {
        final images = await page.loadImages();
        if (images.length == 1) {
          final imageObj = images.first;
          final clipped = imageObj.clipped;
          if (shouldUseEmbeddedImage(
            imageCount: images.length,
            rotation: page.rotation,
            pageWidth: page.width,
            pageHeight: page.height,
            clippedBounds: clipped?.bounds,
            imageWidth: imageObj.width,
            imageHeight: imageObj.height,
          )) {
            final raw = await clipped!.loadImage();
            if (raw != null) {
              try {
                final format = raw.rawFormat;
                final bytes = format == PdfPixelFormat.gray ||
                        format == PdfPixelFormat.bgr ||
                        format == PdfPixelFormat.bgrx
                    ? raw.rawPixels
                    : raw.pixels;
                final encodeFormat = format == PdfPixelFormat.bgraPremul
                    ? PdfPixelFormat.bgra
                    : format;
                return await _encodePixelsFast(
                  pixels: bytes,
                  width: raw.width,
                  height: raw.height,
                  format: encodeFormat,
                );
              } finally {
                raw.dispose();
              }
            }
          }
        }
      } catch (_) {
        // Fall back to full-page rendering if embedded image extraction fails.
      }
    }

    final target = computeRenderSize(page.width, page.height);
    final rendered = await page.render(
      fullWidth: target.width.toDouble(),
      fullHeight: target.height.toDouble(),
      backgroundColor: 0xFFFFFFFF,
    );
    if (rendered == null) {
      throw PdfImportException(
        trUserError('Failed to render PDF page @page.', {
          'page': page.pageNumber,
        }),
      );
    }
    try {
      return await _encodePixelsFast(
        pixels: rendered.pixels,
        width: rendered.width,
        height: rendered.height,
        format: PdfPixelFormat.bgra,
      );
    } finally {
      rendered.dispose();
    }
  }

  static Future<void> _copyFileBounded(
    File source,
    String destinationPath, {
    required int maxBytes,
    bool Function()? isCancelled,
  }) async {
    final input = await source.open();
    try {
      final target = File(destinationPath);
      await target.create(recursive: true);
      final output = await target.open(mode: FileMode.write);
      var total = 0;
      try {
        while (true) {
          _checkCancelled(isCancelled);
          final chunk = await input.read(256 * 1024);
          if (chunk.isEmpty) break;
          total += chunk.length;
          if (total > maxBytes) {
            throw PdfImportException(trUserError('PDF file is too large.'));
          }
          await output.writeFrom(chunk);
        }
        await output.flush();
      } finally {
        await output.close();
      }
    } finally {
      await input.close();
    }
  }

  static void _checkCancelled(bool Function()? isCancelled) {
    if (isCancelled?.call() == true) {
      throw const PdfImportCancelledException();
    }
  }

  /// Imports [file] into `LocalManager().path/<sanitized_title>/`.
  static Future<LocalComic> import(
    File file, {
    PdfImportProgressCallback? onProgress,
    bool Function()? isCancelled,
    PdfPasswordProvider? passwordProvider,
  }) async {
    _checkCancelled(isCancelled);
    final title = file.basenameWithoutExt.trim().isEmpty
        ? 'PDF Comic'
        : file.basenameWithoutExt.trim();
    if (LocalManager().findByName(title) != null) {
      throw Exception(
        trUserError('Comic with name @name already exists.', {'name': title}),
      );
    }

    final isSafSource = file.path.startsWith('android://');
    final isSafDest = LocalManager().path.startsWith('android://');
    Directory? stagingDir;
    Directory? outputStagingDir;
    File localSource = file;
    PdfDocument? document;
    Directory? dest;
    var destinationCreated = false;

    try {
      if (isSafSource) {
        // Some Android SAF providers return 0 or -1 for unknown file sizes.
        // Only reject known-oversized files upfront; _copyFileBounded enforces
        // maxPdfBytes during streaming and real size is validated after staging.
        final safLength = await file.length();
        if (safLength > maxPdfBytes) {
          throw PdfImportException(trUserError('PDF file is too large.'));
        }
        stagingDir = Directory(
          FilePath.join(
            App.cachePath,
            'pdf_import_${DateTime.now().microsecondsSinceEpoch}',
          ),
        );
        await stagingDir.create(recursive: true);
        final stagedPath = FilePath.join(stagingDir.path, 'source.pdf');
        await _copyFileBounded(
          file,
          stagedPath,
          maxBytes: maxPdfBytes,
          isCancelled: isCancelled,
        );
        localSource = File(stagedPath);
      }

      _checkCancelled(isCancelled);

      final fileLength = await localSource.length();
      validatePdfLimits(fileLength: fileLength, pageCount: 1);
      if (!await hasValidPdfHeader(localSource)) {
        throw PdfImportException(trUserError('Invalid PDF file header.'));
      }

      await _ensureInitialized();
      _checkCancelled(isCancelled);

      var passwordCancelled = false;
      PdfPasswordProvider? wrappedPasswordProvider;
      if (passwordProvider != null) {
        wrappedPasswordProvider = () async {
          if (isCancelled?.call() == true) {
            passwordCancelled = true;
            return null;
          }
          final password = await passwordProvider();
          if (password == null) {
            passwordCancelled = true;
          }
          return password;
        };
      }

      try {
        document = await PdfDocument.openFile(
          localSource.path,
          passwordProvider: wrappedPasswordProvider,
        );
      } on PdfPasswordException {
        if (passwordCancelled) {
          throw const PdfImportCancelledException();
        }
        throw PdfPasswordRequiredException(file.name);
      } on PdfException catch (error) {
        throw Exception(
          '${trUserError('Failed to read PDF file.')}\n\n${trUserError('Raw error: @detail', {'detail': error.message})}',
        );
      }

      if (document.isEncrypted && document.pages.isEmpty) {
        throw PdfPasswordRequiredException(file.name);
      }

      final pageCount = document.pages.length;
      validatePdfLimits(fileLength: fileLength, pageCount: pageCount);

      dest = Directory(
        FilePath.join(LocalManager().path, sanitizeFileName(title)),
      );
      if (await dest.exists()) {
        throw Exception(
          trUserError('Target directory already exists: @name', {
            'name': dest.name,
          }),
        );
      }
      final Directory writeDir;
      if (isSafDest) {
        outputStagingDir = Directory(
          FilePath.join(
            App.cachePath,
            'pdf_out_${DateTime.now().microsecondsSinceEpoch}',
          ),
        );
        await outputStagingDir.create(recursive: true);
        writeDir = outputStagingDir;
      } else {
        destinationCreated = true;
        await dest.create(recursive: true);
        writeDir = dest;
      }

      for (var i = 0; i < pageCount; i++) {
        _checkCancelled(isCancelled);
        final page = document.pages[i];
        final jpegBytes = await _convertPageToJpeg(document, page);
        _checkCancelled(isCancelled);

        final fileName = formatPageFileName(i + 1, pageCount, ext: 'jpg');
        await File(FilePath.join(writeDir.path, fileName))
            .writeAsBytes(jpegBytes);
        if (i == 0) {
          await File(
            FilePath.join(writeDir.path, 'cover.jpg'),
          ).writeAsBytes(jpegBytes);
        }
        onProgress?.call(i + 1, pageCount);
      }

      if (isSafDest) {
        _checkCancelled(isCancelled);
        destinationCreated = true;
        await dest.create(recursive: true);
        try {
          await copyDirectoryToSafNative(
            writeDir.path,
            dest.path,
            isCancelled: isCancelled,
          );
        } on CopyCancelledException {
          throw const PdfImportCancelledException();
        }
      }

      return LocalComic(
        id: LocalManager().findValidId(ComicType.local),
        title: title,
        subtitle: '',
        tags: const [],
        comicType: ComicType.local,
        directory: dest.name,
        chapters: null,
        downloadedChapters: const [],
        cover: 'cover.jpg',
        createdAt: DateTime.now(),
        managedByApp: true,
      );
    } catch (_) {
      if (destinationCreated && dest != null) {
        await dest.deleteIgnoreError(recursive: true);
      }
      rethrow;
    } finally {
      await document?.dispose();
      await outputStagingDir?.deleteIgnoreError(recursive: true);
      await stagingDir?.deleteIgnoreError(recursive: true);
    }
  }
}
