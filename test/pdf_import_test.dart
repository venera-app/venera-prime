import 'dart:convert' show ascii, latin1;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/utils/io.dart' show sanitizeFileName;
import 'package:venera/utils/pdf_import.dart';

import 'support/test_translations.dart';

const List<int> _pdfEncPadding = [
  0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41,
  0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
  0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80,
  0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
];

Uint8List _rc4(List<int> key, List<int> data) {
  final s = List<int>.generate(256, (i) => i);
  var j = 0;
  for (var i = 0; i < 256; i++) {
    j = (j + s[i] + key[i % key.length]) & 0xFF;
    final tmp = s[i];
    s[i] = s[j];
    s[j] = tmp;
  }
  final out = Uint8List(data.length);
  var i = 0;
  j = 0;
  for (var k = 0; k < data.length; k++) {
    i = (i + 1) & 0xFF;
    j = (j + s[i]) & 0xFF;
    final tmp = s[i];
    s[i] = s[j];
    s[j] = tmp;
    out[k] = data[k] ^ s[(s[i] + s[j]) & 0xFF];
  }
  return out;
}

Uint8List _padPdfPassword(String pwd) {
  final bytes = [...latin1.encode(pwd), ..._pdfEncPadding];
  return Uint8List.fromList(bytes.sublist(0, 32));
}

Uint8List _md5Bytes(List<int> bytes) =>
    Uint8List.fromList(md5.convert(bytes).bytes);

String _toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

Uint8List _buildMinimalJpegPdf(
  Uint8List jpeg, {
  required int width,
  required int height,
  int rotate = 0,
  String? password,
}) {
  final objects = <int, Uint8List>{};
  List<int>? encKey;
  List<int>? fileId;
  int? encryptObjNum;

  if (password != null) {
    fileId = _md5Bytes(ascii.encode('test-pdf-id-v1'));
    const pVal = -3904;
    final pBytes = ByteData(4)..setUint32(0, pVal & 0xFFFFFFFF, Endian.little);
    var ownerKey = _md5Bytes(_padPdfPassword('${password}_owner'));
    for (var i = 0; i < 50; i++) {
      ownerKey = _md5Bytes(ownerKey);
    }
    var oVal = _rc4(ownerKey, _padPdfPassword(password));
    for (var i = 1; i < 20; i++) {
      oVal = _rc4(ownerKey.map((b) => b ^ i).toList(), oVal);
    }
    var key = _md5Bytes([
      ..._padPdfPassword(password),
      ...oVal,
      ...pBytes.buffer.asUint8List(),
      ...fileId,
    ]);
    for (var i = 0; i < 50; i++) {
      key = _md5Bytes(key);
    }
    encKey = key.sublist(0, 16);
    var uVal = _rc4(encKey, _md5Bytes([..._pdfEncPadding, ...fileId]));
    for (var i = 1; i < 20; i++) {
      uVal = _rc4(encKey.map((b) => b ^ i).toList(), uVal);
    }
    final uEntry = [...uVal, ...List<int>.filled(16, 0)];
    encryptObjNum = 6;
    objects[encryptObjNum] = ascii.encode(
      '<< /Filter /Standard /V 2 /R 3 /Length 128 /P $pVal '
      '/O <${_toHex(oVal)}> /U <${_toHex(uEntry)}> >>',
    );
  }

  List<int> maybeEncrypt(int objNum, List<int> data) {
    if (encKey == null) return data;
    final objNumBytes = ByteData(4)..setUint32(0, objNum, Endian.little);
    final k = _md5Bytes([
      ...encKey,
      ...objNumBytes.buffer.asUint8List().sublist(0, 3),
      0,
      0,
    ]);
    return _rc4(k.sublist(0, 16), data);
  }

  final encJpg = maybeEncrypt(3, jpeg);
  objects[3] = Uint8List.fromList([
    ...ascii.encode(
      '<< /Type /XObject /Subtype /Image /Width $width /Height $height '
      '/ColorSpace /DeviceRGB /BitsPerComponent 8 '
      '/Filter /DCTDecode /Length ${encJpg.length} >>\nstream\n',
    ),
    ...encJpg,
    ...ascii.encode('\nendstream'),
  ]);
  final encContent = maybeEncrypt(
    4,
    ascii.encode('q\n$width 0 0 $height 0 0 cm\n/Im0 Do\nQ\n'),
  );
  objects[4] = Uint8List.fromList([
    ...ascii.encode('<< /Length ${encContent.length} >>\nstream\n'),
    ...encContent,
    ...ascii.encode('\nendstream'),
  ]);
  final rotateEntry = rotate != 0 ? ' /Rotate $rotate' : '';
  objects[5] = ascii.encode(
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $width $height]$rotateEntry '
    '/Resources << /XObject << /Im0 3 0 R >> >> /Contents 4 0 R >>',
  );
  objects[1] = ascii.encode('<< /Type /Catalog /Pages 2 0 R >>');
  objects[2] = ascii.encode('<< /Type /Pages /Kids [5 0 R] /Count 1 >>');

  final out = BytesBuilder();
  out.add([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34, 0x0A]);
  out.add([0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);
  final maxObj = encryptObjNum ?? 5;
  final offsets = <int, int>{};
  for (var num = 1; num <= maxObj; num++) {
    offsets[num] = out.length;
    out.add(ascii.encode('$num 0 obj\n'));
    out.add(objects[num]!);
    out.add(ascii.encode('\nendobj\n'));
  }
  final xrefPos = out.length;
  out.add(ascii.encode('xref\n0 ${maxObj + 1}\n0000000000 65535 f \n'));
  for (var num = 1; num <= maxObj; num++) {
    out.add(
      ascii.encode('${offsets[num].toString().padLeft(10, '0')} 00000 n \n'),
    );
  }
  final idHex = fileId != null ? _toHex(fileId) : '';
  final encryptTrailer = encryptObjNum != null
      ? ' /Encrypt $encryptObjNum 0 R /ID [<$idHex> <$idHex>]'
      : '';
  out.add(
    ascii.encode(
      'trailer\n<< /Size ${maxObj + 1} /Root 1 0 R$encryptTrailer >>\n'
      'startxref\n$xrefPos\n%%EOF\n',
    ),
  );
  return out.toBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ensureTestTranslations);

  group('PdfImport helpers', () {
    test('PdfImportException message is preserved by formatUserError', () {
      const error = PdfImportException('PDF file is empty.');
      expect(formatUserError(error), 'PDF file is empty.');
      expect(
        formatUserError(error),
        isNot(contains('Invalid URL or corrupted data format.')),
      );
    });

    test('PdfPasswordRequiredException includes file name in message', () {
      const error = PdfPasswordRequiredException('secret.pdf');
      expect(error.fileName, 'secret.pdf');
      expect(error.toString(), contains('secret.pdf'));
    });

    test('isValidJpegStream checks SOI, EOI, and trailing whitespace', () {
      expect(
        PdfImport.isValidJpegStream(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0xFF, 0xD9]),
        ),
        isTrue,
      );
      expect(
        PdfImport.isValidJpegStream(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xD9, 0x0D, 0x0A]),
        ),
        isTrue,
      );
      expect(
        PdfImport.isValidJpegStream(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x01]),
        ),
        isFalse,
      );
      expect(
        PdfImport.isValidJpegStream(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47])),
        isFalse,
      );
    });

    test('isPdfHeader validates %PDF- magic strictly', () {
      expect(PdfImport.isPdfHeader('%PDF-1.4\n'.codeUnits), isTrue);
      expect(PdfImport.isPdfHeader('%PDF-2.0'.codeUnits), isTrue);
      expect(PdfImport.isPdfHeader('%PDF-'.codeUnits), isTrue);
      expect(PdfImport.isPdfHeader('%PDF'.codeUnits), isFalse);
      expect(PdfImport.isPdfHeader('PK\x03\x04\x14'.codeUnits), isFalse);
      expect(PdfImport.isPdfHeader(const []), isFalse);
    });

    test('formatPageFileName pads with at least 3 digits', () {
      expect(PdfImport.formatPageFileName(1, 5), '001.jpg');
      expect(PdfImport.formatPageFileName(9, 99), '009.jpg');
      expect(PdfImport.formatPageFileName(12, 999), '012.jpg');
      expect(PdfImport.formatPageFileName(12, 1200), '0012.jpg');
      expect(PdfImport.formatPageFileName(1, 10, ext: 'png'), '001.png');
    });

    test('computeRenderSize scales by DPI and enforces pixel cap', () {
      final normal = PdfImport.computeRenderSize(600, 800, targetDpi: 200);
      expect(normal.width, (600 * 200.0 / 72.0).round());
      expect(normal.height, (800 * 200.0 / 72.0).round());

      final capped = PdfImport.computeRenderSize(
        4000,
        6000,
        targetDpi: 200,
        maxPixels: 4096 * 4096,
      );
      expect(capped.width * capped.height, lessThanOrEqualTo(4096 * 4096));
      expect(capped.width / capped.height, closeTo(4000 / 6000, 0.01));

      expect(
        () => PdfImport.computeRenderSize(0, 800),
        throwsA(isA<PdfImportException>()),
      );
      expect(
        () => PdfImport.computeRenderSize(double.nan, 800),
        throwsA(isA<PdfImportException>()),
      );
    });

    test('validatePdfLimits rejects empty, oversized, and too many pages', () {
      expect(
        () => PdfImport.validatePdfLimits(fileLength: 0, pageCount: 1),
        throwsA(isA<PdfImportException>()),
      );
      expect(
        () => PdfImport.validatePdfLimits(
          fileLength: PdfImport.maxPdfBytes + 1,
          pageCount: 1,
        ),
        throwsA(isA<PdfImportException>()),
      );
      expect(
        () => PdfImport.validatePdfLimits(fileLength: 100, pageCount: 0),
        throwsA(isA<PdfImportException>()),
      );
      expect(
        () => PdfImport.validatePdfLimits(
          fileLength: 100,
          pageCount: PdfImport.maxPages + 1,
        ),
        throwsA(isA<PdfImportException>()),
      );
      expect(
        () => PdfImport.validatePdfLimits(fileLength: 100, pageCount: 10),
        returnsNormally,
      );
    });

    test('shouldUseEmbeddedImage accepts only single unrotated full-page image', () {
      expect(
        PdfImport.shouldUseEmbeddedImage(
          imageCount: 1,
          rotation: PdfPageRotation.none,
          pageWidth: 1000,
          pageHeight: 1400,
          clippedBounds: const PdfRect(0, 1400, 1000, 0),
          imageWidth: 1000,
          imageHeight: 1400,
        ),
        isTrue,
      );
      // Multiple images on the page must fall back to render().
      expect(
        PdfImport.shouldUseEmbeddedImage(
          imageCount: 2,
          rotation: PdfPageRotation.none,
          pageWidth: 1000,
          pageHeight: 1400,
          clippedBounds: const PdfRect(0, 1400, 1000, 0),
          imageWidth: 1000,
          imageHeight: 1400,
        ),
        isFalse,
      );
      // Rotated pages must fall back to render() to preserve orientation.
      expect(
        PdfImport.shouldUseEmbeddedImage(
          imageCount: 1,
          rotation: PdfPageRotation.clockwise90,
          pageWidth: 1000,
          pageHeight: 1400,
          clippedBounds: const PdfRect(0, 1400, 1000, 0),
          imageWidth: 1000,
          imageHeight: 1400,
        ),
        isFalse,
      );
      // Small cropped/inset image must fall back to render().
      expect(
        PdfImport.shouldUseEmbeddedImage(
          imageCount: 1,
          rotation: PdfPageRotation.none,
          pageWidth: 1000,
          pageHeight: 1400,
          clippedBounds: const PdfRect(100, 800, 900, 100),
          imageWidth: 800,
          imageHeight: 700,
        ),
        isFalse,
      );
      // Completely clipped out image must fall back to render().
      expect(
        PdfImport.shouldUseEmbeddedImage(
          imageCount: 1,
          rotation: PdfPageRotation.none,
          pageWidth: 1000,
          pageHeight: 1400,
          clippedBounds: null,
          imageWidth: 1000,
          imageHeight: 1400,
        ),
        isFalse,
      );
      // Oversized embedded image must fall back to bounded render().
      expect(
        PdfImport.shouldUseEmbeddedImage(
          imageCount: 1,
          rotation: PdfPageRotation.none,
          pageWidth: 1000,
          pageHeight: 1400,
          clippedBounds: const PdfRect(0, 1400, 1000, 0),
          imageWidth: 5000,
          imageHeight: 5000,
        ),
        isFalse,
      );
      // Huge dimensions whose 64-bit product overflows must still be rejected.
      expect(
        PdfImport.shouldUseEmbeddedImage(
          imageCount: 1,
          rotation: PdfPageRotation.none,
          pageWidth: 1000,
          pageHeight: 1400,
          clippedBounds: const PdfRect(0, 1400, 1000, 0),
          imageWidth: 0xFFFFFFFF,
          imageHeight: 0xFFFFFFFF,
        ),
        isFalse,
      );
    });

    test('sanitizeFileName caps UTF-8 bytes and prefixes Windows reserved names', () {
      final longCjk = '漫' * 120; // 360 UTF-8 bytes, 120 UTF-16 code units
      final sanitized = sanitizeFileName(longCjk);
      expect(sanitized.length, lessThan(longCjk.length));
      expect(sanitized.codeUnits.isNotEmpty, isTrue);
      // Verify rune boundary safety (valid UTF-8) and byte cap.
      expect(sanitized.length, lessThanOrEqualTo(85));
      expect(sanitizeFileName('CON'), '_CON');
      expect(sanitizeFileName('nul.pdf'), '_nul.pdf');
      expect(sanitizeFileName('com1'), '_com1');
      expect(sanitizeFileName('normal_comic'), 'normal_comic');
    });

    test(
      'encodePixelsToJpeg encodes gray, bgr, bgrx, straight bgra, and premultiplied bgra',
      () {
        final grayJpg = PdfImport.encodePixelsToJpegForTest(
          pixels: Uint8List.fromList([0, 128, 255, 64]),
          width: 2,
          height: 2,
          format: PdfPixelFormat.gray,
        );
        expect(img.decodeJpg(grayJpg), isNotNull);

        final bgrJpg = PdfImport.encodePixelsToJpegForTest(
          pixels: Uint8List.fromList([
            255, 0, 0, // blue in BGR
            0, 0, 255, // red in BGR
            0, 255, 0, // green in BGR
            255, 255, 255,
          ]),
          width: 2,
          height: 2,
          format: PdfPixelFormat.bgr,
        );
        final decodedBgr = img.decodeJpg(bgrJpg)!;
        expect(decodedBgr.width, 2);
        expect(decodedBgr.height, 2);

        // BGRX ignores the unused X byte (0 must not turn into transparent white).
        final bgrxJpg = PdfImport.encodePixelsToJpegForTest(
          pixels: Uint8List.fromList([
            0, 0, 255, 0, // red in BGRX with X=0
            0, 0, 255, 0,
            0, 0, 255, 0,
            0, 0, 255, 0,
          ]),
          width: 2,
          height: 2,
          format: PdfPixelFormat.bgrx,
        );
        final bgrxPixel = img.decodeJpg(bgrxJpg)!.getPixel(0, 0);
        expect(bgrxPixel.r, greaterThan(220));
        expect(bgrxPixel.g, lessThan(40));
        expect(bgrxPixel.b, lessThan(40));

        // Transparent pixel in straight BGRA must composite onto white, not black.
        final bgraJpg = PdfImport.encodePixelsToJpegForTest(
          pixels: Uint8List.fromList([
            0, 0, 0, 0,
            0, 0, 0, 0,
            0, 0, 0, 0,
            0, 0, 0, 0,
          ]),
          width: 2,
          height: 2,
          format: PdfPixelFormat.bgra,
        );
        final bgraPixel = img.decodeJpg(bgraJpg)!.getPixel(0, 0);
        expect(bgraPixel.r, greaterThan(240));
        expect(bgraPixel.g, greaterThan(240));
        expect(bgraPixel.b, greaterThan(240));

        // Premultiplied red (50% alpha: B=0, G=0, R=128, A=128) over white -> ~(255, 127, 127).
        final premulJpg = PdfImport.encodePixelsToJpegForTest(
          pixels: Uint8List.fromList([
            0, 0, 128, 128,
            0, 0, 128, 128,
            0, 0, 128, 128,
            0, 0, 128, 128,
          ]),
          width: 2,
          height: 2,
          format: PdfPixelFormat.bgraPremul,
        );
        final premulPixel = img.decodeJpg(premulJpg)!.getPixel(0, 0);
        expect(premulPixel.r, greaterThan(235));
        expect(premulPixel.g, inInclusiveRange(105, 150));
        expect(premulPixel.b, inInclusiveRange(105, 150));
      },
    );
  });

  group('PdfImport.import', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pdf_import_test_');
      App.dataPath = '${tempDir.path}/data';
      App.cachePath = '${tempDir.path}/cache';
      Directory(App.dataPath).createSync(recursive: true);
      Directory(App.cachePath).createSync(recursive: true);
      final manager = LocalManager();
      manager.close();
      await manager.init();
    });

    tearDown(() async {
      LocalManager().close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('rejects invalid non-PDF file without creating destination', () async {
      final badFile = File('${tempDir.path}/NotAPdf.pdf')
        ..writeAsBytesSync('not a pdf document'.codeUnits);

      await expectLater(
        PdfImport.import(badFile),
        throwsA(isA<PdfImportException>()),
      );
      expect(Directory('${LocalManager().path}/NotAPdf').existsSync(), isFalse);
    });

    test('respects cancellation before opening PDFium', () async {
      final fakeFile = File('${tempDir.path}/CancelMe.pdf')
        ..writeAsBytesSync('%PDF-1.4\n'.codeUnits);

      await expectLater(
        PdfImport.import(fakeFile, isCancelled: () => true),
        throwsA(isA<PdfImportCancelledException>()),
      );
      expect(Directory('${LocalManager().path}/CancelMe').existsSync(), isFalse);
    });

    test('imports a generated JPEG-backed PDF end-to-end via PDFium', () async {
      await pdfrxInitialize(tmpPath: App.cachePath);
      final canvas = img.Image(width: 200, height: 300);
      img.fill(canvas, color: img.ColorRgb8(240, 200, 120));
      final jpegBytes = img.encodeJpg(canvas, quality: 90);

      final doc = await PdfDocument.createFromJpegData(
        jpegBytes,
        width: 200,
        height: 300,
        sourceName: 'memory:test_comic',
      );
      late final Uint8List pdfBytes;
      try {
        // Verify raw DCTDecode JPEG pass-through matches original bytes.
        final extracted = await PdfImport.tryExtractRawJpegForTest(
          doc,
          doc.pages.first,
        );
        expect(extracted, isNotNull);
        expect(extracted, jpegBytes);
        pdfBytes = await doc.encodePdf();
      } finally {
        await doc.dispose();
      }

      final pdfFile = File('${tempDir.path}/Sample Comic.PDF')
        ..writeAsBytesSync(pdfBytes);
      final progress = <(int, int)>[];

      final comic = await PdfImport.import(
        pdfFile,
        onProgress: (current, total) => progress.add((current, total)),
      );

      expect(comic.title, 'Sample Comic');
      expect(comic.managedByApp, isTrue);
      expect(comic.cover, 'cover.jpg');
      expect(comic.chapters, isNull);
      expect(progress, [(1, 1)]);

      final outDir = Directory(comic.baseDir);
      expect(outDir.existsSync(), isTrue);
      final pageFile = File('${outDir.path}/001.jpg');
      final coverFile = File('${outDir.path}/cover.jpg');
      expect(pageFile.existsSync(), isTrue);
      expect(coverFile.existsSync(), isTrue);
      final decoded = img.decodeJpg(pageFile.readAsBytesSync());
      expect(decoded, isNotNull);
      expect(decoded!.width, 200);
      expect(decoded.height, 300);
      // Output JPEG must be byte-for-byte identical via raw DCTDecode fast path.
      expect(pageFile.readAsBytesSync(), jpegBytes);
    });

    test('rolls back destination on corrupt PDF open failure', () async {
      final corrupt = File('${tempDir.path}/Corrupt Comic.pdf')
        ..writeAsBytesSync('%PDF-1.4\nnot valid pdf body\n'.codeUnits);

      await expectLater(
        PdfImport.import(corrupt),
        throwsA(isA<Exception>()),
      );
      expect(
        Directory('${LocalManager().path}/Corrupt Comic').existsSync(),
        isFalse,
      );
    });

    test('cleans up destination when cancelled mid-import', () async {
      await pdfrxInitialize(tmpPath: App.cachePath);
      final canvas = img.Image(width: 100, height: 120);
      img.fill(canvas, color: img.ColorRgb8(80, 140, 220));
      final jpegBytes = img.encodeJpg(canvas, quality: 85);

      final doc1 = await PdfDocument.createFromJpegData(
        jpegBytes,
        width: 100,
        height: 120,
        sourceName: 'memory:page1',
      );
      final doc2 = await PdfDocument.createFromJpegData(
        jpegBytes,
        width: 100,
        height: 120,
        sourceName: 'memory:page2',
      );
      late final Uint8List pdfBytes;
      try {
        doc1.pages = [doc1.pages.first, doc2.pages.first];
        await doc1.assemble();
        pdfBytes = await doc1.encodePdf();
      } finally {
        await doc1.dispose();
        await doc2.dispose();
      }

      final pdfFile = File('${tempDir.path}/Cancel Mid Import.pdf')
        ..writeAsBytesSync(pdfBytes);
      var cancelled = false;
      await expectLater(
        PdfImport.import(
          pdfFile,
          onProgress: (current, total) {
            if (current == 1) cancelled = true;
          },
          isCancelled: () => cancelled,
        ),
        throwsA(isA<PdfImportCancelledException>()),
      );
      expect(
        Directory('${LocalManager().path}/Cancel Mid Import').existsSync(),
        isFalse,
      );
    });

    test('falls back to page.render for rotated pages', () async {
      await pdfrxInitialize(tmpPath: App.cachePath);
      final canvas = img.Image(width: 100, height: 200);
      img.fill(canvas, color: img.ColorRgb8(60, 180, 100));
      final jpegBytes = img.encodeJpg(canvas, quality: 90);

      final pdfBytes = _buildMinimalJpegPdf(
        jpegBytes,
        width: 100,
        height: 200,
        rotate: 90,
      );
      final pdfFile = File('${tempDir.path}/Rotated Comic.pdf')
        ..writeAsBytesSync(pdfBytes);

      final comic = await PdfImport.import(pdfFile);
      final decoded = img.decodeJpg(
        File('${comic.baseDir}/001.jpg').readAsBytesSync(),
      )!;
      expect(decoded.width, greaterThan(decoded.height));
    });

    test('handles encrypted PDF skip, password retry, and cancel', () async {
      await pdfrxInitialize(tmpPath: App.cachePath);
      final canvas = img.Image(width: 100, height: 140);
      img.fill(canvas, color: img.ColorRgb8(200, 100, 150));
      final jpegBytes = img.encodeJpg(canvas, quality: 88);

      final pdfBytes = _buildMinimalJpegPdf(
        jpegBytes,
        width: 100,
        height: 140,
        password: 'secret',
      );
      final pdfFile = File('${tempDir.path}/Locked Comic.pdf')
        ..writeAsBytesSync(pdfBytes);

      // Batch mode (no passwordProvider) must throw PdfPasswordRequiredException.
      await expectLater(
        PdfImport.import(pdfFile),
        throwsA(isA<PdfPasswordRequiredException>()),
      );
      expect(
        Directory('${LocalManager().path}/Locked Comic').existsSync(),
        isFalse,
      );

      // User cancels password prompt -> PdfImportCancelledException.
      await expectLater(
        PdfImport.import(pdfFile, passwordProvider: () async => null),
        throwsA(isA<PdfImportCancelledException>()),
      );
      expect(
        Directory('${LocalManager().path}/Locked Comic').existsSync(),
        isFalse,
      );

      // Wrong password followed by correct password retries and succeeds.
      var attempts = 0;
      final comic = await PdfImport.import(
        pdfFile,
        passwordProvider: () async => attempts++ == 0 ? 'wrong' : 'secret',
      );
      expect(attempts, 2);
      expect(File('${comic.baseDir}/001.jpg').existsSync(), isTrue);
      expect(File('${comic.baseDir}/001.jpg').readAsBytesSync(), jpegBytes);
    });
  });
}
