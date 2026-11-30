import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:memex/data/services/asset_safety_service.dart';
import 'package:memex/utils/logger.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:memex/utils/async_work_queue.dart';

typedef TempDirectoryProvider = Future<Directory> Function();
typedef NetworkImageFetcher = Future<http.Response> Function(Uri uri);
typedef ImageHeaderReader = Future<(int, int)?> Function(String path);

typedef ImageFileCompressor = Future<String?> Function({
  required String sourcePath,
  required String targetPath,
  required int maxWidth,
  required int maxHeight,
  required int quality,
});

class ImagePreviewUnavailable implements Exception {
  final String reason;

  const ImagePreviewUnavailable(this.reason);

  @override
  String toString() => reason;
}

class ImagePreviewFile {
  final File file;
  final String contentType;
  final bool cacheHit;

  const ImagePreviewFile({
    required this.file,
    required this.contentType,
    required this.cacheHit,
  });
}

class ImagePreviewCacheService {
  ImagePreviewCacheService({
    TempDirectoryProvider? tempDirectoryProvider,
    ImageFileCompressor? compressor,
    NetworkImageFetcher? networkImageFetcher,
    ImageHeaderReader? headerReader,
  })  : _tempDirectoryProvider = tempDirectoryProvider ?? getTemporaryDirectory,
        _compressor = compressor ?? _defaultCompressor,
        _networkImageFetcher = networkImageFetcher ?? http.get,
        _headerReader =
            headerReader ?? AssetSafetyService.instance.readHeaderDimensions;

  static final ImagePreviewCacheService instance = ImagePreviewCacheService();

  static const int maxPreviewSide = 768;
  static const int previewQuality = 80;
  static const String cacheDirectoryName = 'image_cache';
  static const String cacheFileSuffix = '.thumb';
  static const int maxRequestedSide = 4096;
  static int displayBucket(int pixels) =>
      ((pixels.clamp(1, maxRequestedSide) + 63) ~/ 64) * 64;

  static const _channel = MethodChannel('com.memexlab.memex/image_thumbnail');

  final TempDirectoryProvider _tempDirectoryProvider;
  final ImageFileCompressor _compressor;
  final NetworkImageFetcher _networkImageFetcher;
  final ImageHeaderReader _headerReader;
  final AsyncWorkQueue _previewQueue = AsyncWorkQueue(maxConcurrent: 2);
  final Map<String, Future<ImagePreviewFile>> _pending = {};
  Future<void> _clearBarrier = Future<void>.value();
  final Logger _logger = getLogger('ImagePreviewCacheService');

  static Future<String?> _defaultCompressor({
    required String sourcePath,
    required String targetPath,
    required int maxWidth,
    required int maxHeight,
    required int quality,
  }) async {
    if (Platform.isIOS) {
      final success = await _channel.invokeMethod<bool>('create', {
        'source': sourcePath,
        'target': targetPath,
        'maxSide': maxWidth,
        'quality': quality,
      });
      return success == true ? targetPath : null;
    }
    final buffer = await ui.ImmutableBuffer.fromFilePath(sourcePath);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final scale = math.min(1.0,
          math.min(maxWidth / descriptor.width, maxHeight / descriptor.height));
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      image = (await codec.getNextFrame()).image;
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return null;
      await File(targetPath).writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
      return targetPath;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  static bool isPreviewableImagePath(String filePath) {
    final extension = path.extension(filePath).toLowerCase();
    return AssetSafetyService.imageExtensions.contains(extension);
  }

  Future<File> cacheFileForSource(String source,
      {int maxSide = maxPreviewSide}) async {
    final cacheDir = await _cacheDirectory();
    final filenameHash = md5.convert(utf8.encode(source)).toString();
    return File(path.join(cacheDir.path,
        '${filenameHash}_v2_${maxSide.clamp(1, maxRequestedSide)}$cacheFileSuffix'));
  }

  /// Removes previews derived from workspace files or downloaded image URLs.
  ///
  /// Backup restore replaces the workspace wholesale, so path-based cache
  /// entries cannot be trusted afterward. Normal reads remain path-only and
  /// pay no file-version lookup cost.
  Future<void> clear() {
    final previousClear = _clearBarrier;
    final pending = _pending.values.toList();
    // New reads cannot reuse work from before a workspace restore.
    _pending.clear();
    final clearing = () async {
      await previousClear;
      await Future.wait(pending.map((job) async {
        try {
          await job;
        } catch (_) {
          // A failed generation must not prevent cache clearing.
        }
      }));
      final tempDir = await _tempDirectoryProvider();
      final cacheDir = Directory(path.join(tempDir.path, cacheDirectoryName));
      if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
    }();
    // Report a clear failure to its caller without poisoning future reads.
    _clearBarrier =
        clearing.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return clearing;
  }

  Future<ImagePreviewFile> getOrCreatePreview({
    required String source,
    required bool isLocalFile,
    int maxSide = maxPreviewSide,
  }) {
    final side = maxSide.clamp(1, maxRequestedSide);
    final key = '$isLocalFile:$side:$source';
    final existing = _pending[key];
    if (existing != null) return existing;
    final barrier = _clearBarrier;
    final job = () async {
      await barrier;
      return _getOrCreatePreview(
          source: source, isLocalFile: isLocalFile, maxSide: side);
    }();
    _pending[key] = job;
    void release() {
      if (identical(_pending[key], job)) _pending.remove(key);
    }

    unawaited(job.then<void>((_) => release(),
        onError: (Object _, StackTrace __) => release()));
    return job;
  }

  Future<ImagePreviewFile> _getOrCreatePreview({
    required String source,
    required bool isLocalFile,
    required int maxSide,
  }) async {
    if (source.isEmpty) {
      throw const ImagePreviewUnavailable('image source is empty');
    }

    if (isLocalFile && !await File(source).exists()) {
      throw ImagePreviewUnavailable('source image is missing: $source');
    }
    final cacheFile = await cacheFileForSource(source, maxSide: maxSide);
    if (await cacheFile.exists()) {
      return ImagePreviewFile(
        file: cacheFile,
        contentType: await detectImageContentType(cacheFile.path),
        cacheHit: true,
      );
    }

    await cacheFile.parent.create(recursive: true);
    return _previewQueue.run(() => _createPreviewFile(
          source: source,
          isLocalFile: isLocalFile,
          cacheFile: cacheFile,
          maxSide: maxSide,
        ));
  }

  Future<ImagePreviewFile> _createPreviewFile({
    required String source,
    required bool isLocalFile,
    required File cacheFile,
    required int maxSide,
  }) async {
    String sourcePath = source;
    final workDir = await cacheFile.parent.createTemp('preview_');
    final staged = File(path.join(workDir.path, 'thumbnail'));

    try {
      if (!isLocalFile) {
        _logger.info('Downloading network image preview source: $source');
        final http.Response response;
        try {
          response = await _networkImageFetcher(Uri.parse(source))
              .timeout(const Duration(seconds: 20));
        } on TimeoutException {
          throw const ImagePreviewUnavailable('image download timed out');
        }
        if (response.statusCode != 200) {
          throw ImagePreviewUnavailable(
            'failed to download image: ${response.statusCode}',
          );
        }

        final extension = _networkImageExtension(response, source);
        final tempDownloadFile =
            File(path.join(workDir.path, 'source$extension'));
        await tempDownloadFile.writeAsBytes(response.bodyBytes);
        sourcePath = tempDownloadFile.path;
      }

      // Preserve small PNGs and animations byte-for-byte. Larger files and
      // formats needing conversion go directly to a size-limited decoder.
      final canCopy = const {'.png', '.gif', '.jpg', '.jpeg', '.webp'}
              .contains(path.extension(sourcePath).toLowerCase()) &&
          await File(sourcePath).length() <= 1024 * 1024;
      final dimensions = canCopy ? await _headerReader(sourcePath) : null;
      if (dimensions != null &&
          dimensions.$1 > 0 &&
          dimensions.$2 > 0 &&
          dimensions.$1 <= maxSide &&
          dimensions.$2 <= maxSide) {
        await File(sourcePath).copy(staged.path);
      } else {
        final result = await _compressor(
          sourcePath: sourcePath,
          targetPath: staged.path,
          maxWidth: maxSide,
          maxHeight: maxSide,
          quality: previewQuality,
        );
        if (result == null ||
            !await staged.exists() ||
            await staged.length() == 0) {
          throw const ImagePreviewUnavailable('thumbnail generation failed');
        }
      }
      final contentType = await detectImageContentType(staged.path);
      await staged.rename(cacheFile.path);
      return ImagePreviewFile(
          file: cacheFile, contentType: contentType, cacheHit: false);
    } on ImagePreviewUnavailable {
      rethrow;
    } catch (error) {
      throw ImagePreviewUnavailable('thumbnail generation failed: $error');
    } finally {
      await workDir.delete(recursive: true);
    }
  }

  static String _networkImageExtension(http.Response response, String source) {
    final mimeType =
        response.headers['content-type']?.split(';').first.trim().toLowerCase();
    final fromMime = switch (mimeType) {
      'image/jpeg' || 'image/jpg' => '.jpg',
      'image/png' => '.png',
      'image/gif' => '.gif',
      'image/webp' => '.webp',
      'image/bmp' => '.bmp',
      'image/heic' => '.heic',
      'image/heif' => '.heif',
      'image/tiff' => '.tiff',
      _ => null,
    };
    if (fromMime != null) return fromMime;

    final sourceExtension =
        path.extension(Uri.parse(source).path).toLowerCase();
    if (AssetSafetyService.imageExtensions.contains(sourceExtension)) {
      return sourceExtension;
    }
    throw const ImagePreviewUnavailable('unsupported network image type');
  }

  Future<Directory> _cacheDirectory() async {
    final tempDir = await _tempDirectoryProvider();
    final cacheDir = Directory(path.join(tempDir.path, cacheDirectoryName));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return cacheDir;
  }

  static Future<String> detectImageContentType(String filePath) async {
    final file = File(filePath);
    final stream = file.openRead(0, 16);
    final chunks = await stream.toList();
    final bytes = chunks.expand((chunk) => chunk).toList(growable: false);

    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return 'image/jpeg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0d &&
        bytes[5] == 0x0a &&
        bytes[6] == 0x1a &&
        bytes[7] == 0x0a) {
      return 'image/png';
    }
    if (bytes.length >= 6) {
      final signature = String.fromCharCodes(bytes.take(6));
      if (signature == 'GIF87a' || signature == 'GIF89a') {
        return 'image/gif';
      }
    }
    if (bytes.length >= 12) {
      final riff = String.fromCharCodes(bytes.sublist(0, 4));
      final webp = String.fromCharCodes(bytes.sublist(8, 12));
      if (riff == 'RIFF' && webp == 'WEBP') {
        return 'image/webp';
      }
    }

    return 'image/jpeg';
  }
}
