import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/asset_safety_service.dart';
import 'package:memex/data/services/image_preview_cache_service.dart';
import 'package:memex/ui/core/widgets/local_image.dart';
import 'package:memex/domain/models/card_detail_model.dart';
import 'package:memex/domain/models/native_photo_selection.dart';
import 'package:memex/domain/models/prepared_photo_attachment.dart';
import 'package:memex/ui/chat/view_models/photo_attachments_viewmodel.dart';
import 'package:memex/ui/chat/widgets/selected_photo_attachment.dart';
import 'package:memex/ui/timeline/widgets/timeline/asset_header_gallery.dart';

// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _GalleryPaths extends PathProviderPlatform {
  _GalleryPaths(this.temp);
  final Directory temp;
  @override
  Future<String?> getTemporaryPath() async => temp.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('memex_local_image_');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _GalleryPaths(tempDir);
    addTearDown(() => PathProviderPlatform.instance = previous);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets(
    'shows a placeholder when a long PNG has no decodable pixels',
    (tester) async {
      final image = File('${tempDir.path}/long.png');
      image.writeAsBytesSync(_pngHeader(width: 1000, height: 13000));

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 160,
            height: 120,
            child: LocalImage(
                url: image.path,
                fit: BoxFit.cover,
                previewCacheService: ImagePreviewCacheService(
                    tempDirectoryProvider: () async => tempDir)),
          ),
        ),
      );

      await _pumpUntil(
          tester,
          () => find
              .byIcon(Icons.image_not_supported_outlined)
              .evaluate()
              .isNotEmpty);

      expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    },
  );

  test('analysis keeps pixel and long-edge limits for high-resolution images',
      () {
    for (final (name, w, h, reason) in [
      ('phone', 4217, 6325, 'pixel count'),
      ('long', 1000, 13000, 'long edge'),
    ]) {
      final image = File('${tempDir.path}/$name.png')
        ..writeAsBytesSync(_pngHeader(width: w, height: h));
      final report = AssetSafetyService.instance.inspectFileSync(image.path);
      expect(report.safeForAnalysis, isFalse);
      expect(report.reason, contains(reason));
    }
  });

  testWidgets(
    'shows a placeholder when a downloaded image has no decodable pixels',
    (tester) async {
      final service = ImagePreviewCacheService(
          tempDirectoryProvider: () async => tempDir,
          networkImageFetcher: (_) async => http.Response.bytes(
              _pngHeader(width: 1000, height: 13000), 200,
              headers: {'content-type': 'image/png'}));
      await tester.pumpWidget(MaterialApp(
          home: SizedBox(
              width: 160,
              height: 120,
              child: LocalImage(
                  url: 'https://example.test/long.png',
                  previewCacheService: service,
                  fit: BoxFit.cover))));
      await _pumpUntil(
          tester,
          () => find
              .byIcon(Icons.image_not_supported_outlined)
              .evaluate()
              .isNotEmpty);

      expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    },
  );

  test(
      'provider resolves undecodable local images to a transparent placeholder',
      () async {
    final image = File('${tempDir.path}/long.png');
    image.writeAsBytesSync(_pngHeader(width: 1000, height: 13000));
    final info = await _resolve(LocalImage.provider(image.path));
    addTearDown(info.dispose);
    expect(info.image.width, 1);
    expect(info.image.height, 1);
    final pixels = await info.image.toByteData();
    expect(pixels!.getUint8(3), 0);
  });

  test('detail viewer uses the cached preview of a 48 MP HEIC', () async {
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _GalleryPaths(tempDir);
    addTearDown(() => PathProviderPlatform.instance = previousPaths);
    final file = await File('test/fixtures/48mp.heic')
        .copy('${tempDir.path}/photo.HEIC');
    final report = await AssetSafetyService.instance.inspectFile(file.path);
    expect((report.width, report.height), (8064, 6048));
    expect(report.safeForAnalysis, isFalse);
    expect(
        (await AssetSafetyService.instance.inspectFile(file.path))
            .safeForPreview,
        isFalse);

    final preview =
        await ImagePreviewCacheService.instance.cacheFileForSource(file.path);
    await preview.writeAsBytes(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC'));
    final info = await _resolve(LocalImage.provider(file.path));
    addTearDown(info.dispose);
    final pixels = await info.image.toByteData();
    expect(pixels!.buffer.asUint8List().take(4), [255, 0, 0, 255]);
  }, skip: !(Platform.isMacOS || Platform.isIOS));

  test('provider still decodes safe local image pixels', () async {
    final image = File('${tempDir.path}/safe.png');
    image.writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
    final info = await _resolve(LocalImage.provider(image.path));
    addTearDown(info.dispose);
    expect(info.image.width, 1);
    final pixels = await info.image.toByteData();
    expect(pixels!.getUint8(3), greaterThan(0));
  });

  testWidgets('card thumbnails preserve portrait and landscape proportions',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    const previewKey = ValueKey('photo previews');
    final sources = <File>[];
    for (final (width, height) in [(64, 32), (32, 64)]) {
      final photo = img.Image(width: width, height: height);
      // A centered square and colored end bands reveal stretching and cropping.
      for (final pixel in photo) {
        final x = pixel.x - width ~/ 2;
        final y = pixel.y - height ~/ 2;
        final along = width > height ? x : y;
        if (x >= -8 && x < 8 && y >= -8 && y < 8) {
          pixel.setRgb(251, 209, 83);
        } else if (along < -16) {
          pixel.setRgb(44, 105, 158);
        } else if (along >= 16) {
          pixel.setRgb(219, 115, 83);
        } else {
          pixel.setRgb(38, 115, 99);
        }
      }
      sources.add(File('${tempDir.path}/${width}x$height.png')
        ..writeAsBytesSync(img.encodePng(photo)));
    }

    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: RepaintBoundary(
          key: previewKey,
          child: ColoredBox(
            color: const Color(0xFFF1F3F5),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final fit in [BoxFit.contain, BoxFit.cover])
                Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final source in sources)
                    Padding(
                      padding: const EdgeInsets.all(4),
                      child: LocalImage(
                        url: source.path,
                        width: 48,
                        height: 48,
                        fit: fit,
                        filterQuality: FilterQuality.none,
                      ),
                    ),
                ]),
            ]),
          ),
        ),
      ),
    ));
    final rendered = find.descendant(
        of: find.byKey(previewKey), matching: find.byType(RawImage));
    await _pumpUntil(tester, () {
      final images = tester.widgetList<RawImage>(rendered);
      return images.length == 4 && images.every((image) => image.image != null);
    });
    expect(
        tester
            .widgetList<RawImage>(rendered)
            .map((w) => (w.image!.width, w.image!.height)),
        [(64, 32), (32, 64), (64, 32), (32, 64)]);
    await expectLater(find.byKey(previewKey),
        matchesGoldenFile('goldens/card_photo_proportions.png'));
  });

  testWidgets(
      'card constraints and pixel density select reusable disk thumbnails',
      (tester) async {
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    final source = File('${tempDir.path}/card.HEIC')..writeAsBytesSync([1]);
    final sizes = <int>[];
    final service = ImagePreviewCacheService(
        tempDirectoryProvider: () async => tempDir,
        compressor: (
            {required sourcePath,
            required targetPath,
            required maxWidth,
            required maxHeight,
            required quality}) async {
          sizes.add(maxWidth);
          await File(targetPath).writeAsBytes(png);
          return targetPath;
        });
    Future<void> show(double width) async {
      await tester.pumpWidget(MaterialApp(
          home: Center(
              child: SizedBox(
        width: width,
        height: 46,
        child: LocalImage(
            url: source.path, fit: BoxFit.cover, previewCacheService: service),
      ))));
      final raw = find.byType(RawImage);
      await _pumpUntil(
          tester,
          () =>
              raw.evaluate().length == 1 &&
              tester.widget<RawImage>(raw).image != null);
    }

    await show(72);
    await show(320);
    await show(72);
    expect(sizes, [192, 640]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'an exported picker attachment displays when the native thumbnail is absent',
      (tester) async {
    final source = File('${tempDir.path}/photo.png')
      ..writeAsBytesSync(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC'));
    final item = SelectedPhotoAttachment.native(
        const NativePhotoSelection(id: 'picked'))
      ..prepared =
          PreparedPhotoAttachment(path: source.path, originalName: 'photo.png');
    var removed = false;
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: SelectedPhotoAttachmentThumb(
      item: item,
      onRemove: () => removed = true,
      onRetry: () {},
    ))));
    final raw = find.descendant(
        of: find.byType(LocalImage), matching: find.byType(RawImage));
    await _pumpUntil(
        tester,
        () =>
            raw.evaluate().length == 1 &&
            tester.widget<RawImage>(raw).image != null);
    expect(tester.getSize(raw), const Size.square(72));
    final pixels = await tester
        .runAsync(() => tester.widget<RawImage>(raw).image!.toByteData());
    expect(pixels!.buffer.asUint8List().take(4), [255, 0, 0, 255]);
    await tester.tap(find.byKey(const ValueKey('remove-photo-picked')));
    expect(removed, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('late failure from a recycled image cannot replace the new image',
      (tester) async {
    final oldFile = File('${tempDir.path}/old.png');
    oldFile.writeAsBytesSync(_pngHeader(width: 1000, height: 13000));
    final newFile = File('${tempDir.path}/new.png');
    newFile.writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
    final inspection = Completer<(int, int)?>();
    final started = Completer<void>();
    final service = ImagePreviewCacheService(
        tempDirectoryProvider: () async => tempDir,
        headerReader: (file) {
          if (file == oldFile.path) {
            if (!started.isCompleted) started.complete();
            return inspection.future;
          }
          return AssetSafetyService.instance.readHeaderDimensions(file);
        });
    Widget page(String source) => MaterialApp(
        home: SizedBox(
            child: Center(
                child: SizedBox.square(
                    dimension: 64,
                    child: LocalImage(
                        key: const ValueKey('recycled'),
                        url: source,
                        previewCacheService: service)))));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(page(oldFile.path));
    await _pumpUntil(tester, () => started.isCompleted);
    var oldFinished = false;
    unawaited(service
        .getOrCreatePreview(
            source: oldFile.path, isLocalFile: true, maxSide: 64)
        .then<void>((_) => oldFinished = true,
            onError: (Object _, StackTrace __) {
      oldFinished = true;
    }));
    await tester.pumpWidget(page(newFile.path));
    await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
    final displayed = tester.widget<Image>(find.byType(Image)).image;
    inspection.complete((1000, 13000));
    await _pumpUntil(tester, () => oldFinished);
    expect(find.byIcon(Icons.image_not_supported_outlined), findsNothing);
    expect(tester.widget<Image>(find.byType(Image)).image, displayed);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('slow source inspection leaves the page interactive',
      (tester) async {
    final image = File('${tempDir.path}/photo.png');
    image.writeAsBytesSync(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
    final inspection = Completer<(int, int)?>();
    final started = Completer<void>();
    final service = ImagePreviewCacheService(
        tempDirectoryProvider: () async => tempDir,
        headerReader: (file) {
          if (file == image.path) {
            if (!started.isCompleted) started.complete();
            return inspection.future;
          }
          return AssetSafetyService.instance.readHeaderDimensions(file);
        });
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
                    body: Column(children: [
                  SizedBox(
                      width: 160,
                      height: 120,
                      child: LocalImage(
                          url: image.path, previewCacheService: service)),
                  TextButton(
                      onPressed: () => setState(() => taps++),
                      child: Text('taps $taps')),
                ])))));
    await _pumpUntil(tester, () => started.isCompleted);
    expect(started.isCompleted, isTrue);
    await tester.tap(find.text('taps 0'));
    await tester.pump();
    expect(find.text('taps 1'), findsOneWidget);
    expect(inspection.isCompleted, isFalse);
    inspection.complete((1, 1));
    await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('taps 1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'swiping the detail gallery shows the pixels of the selected attachment',
      (tester) async {
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _GalleryPaths(tempDir);
    addTearDown(() => PathProviderPlatform.instance = previousPaths);
    final red = File('${tempDir.path}/red.png')
      ..writeAsBytesSync(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC'));
    final blue = File('${tempDir.path}/blue.png')
      ..writeAsBytesSync(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC'));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AssetHeaderGallery(
      assets: [
        for (final file in [red, blue]) AssetData(type: 'image', url: file.path)
      ],
    ))));

    Future<void> expectPixel(File file, List<int> rgba) async {
      final tile =
          find.byWidgetPredicate((w) => w is LocalImage && w.url == file.path);
      final raw = find.descendant(of: tile, matching: find.byType(RawImage));
      await _pumpUntil(
          tester,
          () =>
              raw.evaluate().length == 1 &&
              tester.widget<RawImage>(raw).image != null);
      expect(tester.getCenter(tile).dx,
          closeTo(tester.getCenter(find.byType(PageView)).dx, 1));
      final pixels = await tester
          .runAsync(() => tester.widget<RawImage>(raw).image!.toByteData());
      expect(pixels!.buffer.asUint8List().take(4), rgba);
    }

    await expectPixel(red, [255, 0, 0, 255]);
    await tester.fling(find.byType(PageView), const Offset(-650, 0), 1400);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await expectPixel(blue, [0, 0, 255, 255]);
    await tester.fling(find.byType(PageView), const Offset(650, 0), 1400);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await expectPixel(red, [255, 0, 0, 255]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

List<int> _pngHeader({required int width, required int height}) {
  final bytes = Uint8List(33);
  bytes.setAll(0, const [
    0x89,
    0x50,
    0x4e,
    0x47,
    0x0d,
    0x0a,
    0x1a,
    0x0a,
    0x00,
    0x00,
    0x00,
    0x0d,
    0x49,
    0x48,
    0x44,
    0x52,
  ]);
  _writeUint32Be(bytes, 16, width);
  _writeUint32Be(bytes, 20, height);
  bytes.setAll(24, const [
    0x08,
    0x02,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
  ]);
  return bytes;
}

void _writeUint32Be(Uint8List bytes, int offset, int value) {
  bytes[offset] = (value >> 24) & 0xff;
  bytes[offset + 1] = (value >> 16) & 0xff;
  bytes[offset + 2] = (value >> 8) & 0xff;
  bytes[offset + 3] = value & 0xff;
}

Future<ImageInfo> _resolve(ImageProvider provider) {
  final result = Completer<ImageInfo>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late ImageStreamListener listener;
  listener = ImageStreamListener((info, _) {
    if (!result.isCompleted) result.complete(info);
  }, onError: (Object error, StackTrace? stack) {
    if (!result.isCompleted) result.completeError(error, stack);
  });
  stream.addListener(listener);
  return result.future.whenComplete(() => stream.removeListener(listener));
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var attempt = 0; attempt < 100 && !done(); attempt++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(done(), isTrue,
      reason: 'Asynchronous image load did not reach its expected state');
}
