import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;
import 'package:shimmer/shimmer.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/image_preview_cache_service.dart';
import 'package:memex/utils/logger.dart';

final Logger _logger = getLogger('LocalImage');

/// Converts a logical display extent to a bounded thumbnail size in pixels.
@visibleForTesting
int? localImageDecodePixels(double? logicalSize, double devicePixelRatio) {
  if (logicalSize == null || !logicalSize.isFinite || logicalSize <= 0) {
    return null;
  }
  final pixels = (logicalSize * devicePixelRatio).round();
  if (pixels < 1) return 1;
  if (pixels > 4096) return 4096;
  return pixels;
}

final Uint8List _transparentPng = Uint8List.fromList(const [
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
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1f,
  0x15,
  0xc4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0a,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9c,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0d,
  0x0a,
  0x2d,
  0xb4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4e,
  0x44,
  0xae,
  0x42,
  0x60,
  0x82,
]);

/// Image widget that handles local server URL and local file path
/// - If URL starts with http://127.0.0.1, parse as local file path and use Image.file
/// - If URL does not start with http (local path), use Image.file
/// - else use Image.network for remote images
class LocalImage extends StatelessWidget {
  /// Image URL
  final String url;

  @visibleForTesting
  final ImagePreviewCacheService? previewCacheService;

  /// Box fit
  final BoxFit? fit;

  /// Image width
  final double? width;

  /// Image height
  final double? height;

  /// Alignment
  final AlignmentGeometry alignment;

  /// Repeat mode
  final ImageRepeat repeat;

  /// Center slice (for nine-patch)
  final Rect? centerSlice;

  /// Match text direction
  final bool matchTextDirection;

  /// Gapless playback
  final bool gaplessPlayback;

  /// Anti-alias
  final bool isAntiAlias;

  /// Filter quality
  final FilterQuality filterQuality;

  /// Error builder
  final ImageErrorWidgetBuilder? errorBuilder;

  /// Frame builder
  final ImageFrameBuilder? frameBuilder;

  /// Semantic label
  final String? semanticLabel;

  /// Exclude from semantics
  final bool excludeFromSemantics;

  /// Cache width
  final int? cacheWidth;

  /// Cache height
  final int? cacheHeight;

  /// Color
  final Color? color;

  /// Color blend mode
  final BlendMode? colorBlendMode;

  const LocalImage({
    super.key,
    required this.url,
    this.previewCacheService,
    this.fit,
    this.width,
    this.height,
    this.alignment = Alignment.center,
    this.repeat = ImageRepeat.noRepeat,
    this.centerSlice,
    this.matchTextDirection = false,
    this.gaplessPlayback = false,
    this.isAntiAlias = false,
    this.filterQuality = FilterQuality.low,
    this.errorBuilder,
    this.frameBuilder,
    this.semanticLabel,
    this.excludeFromSemantics = false,
    this.cacheWidth,
    this.cacheHeight,
    this.color,
    this.colorBlendMode,
  });

  /// Parse file path from local server URL
  /// URL format: http://127.0.0.1:port/assets/{userId}/{filename}?token=xxx
  /// file path format: {dataRoot}/workspace/_{userId}/Facts/assets/{filename}
  static String? _parseLocalFilePath(String url) {
    if (!url.startsWith('http://127.0.0.1')) {
      return null;
    }

    try {
      final uri = Uri.parse(url);
      final pathSegments = uri.pathSegments;

      // path format: /assets/{userId}/{filename}
      if (pathSegments.length < 3 || pathSegments[0] != 'assets') {
        return null;
      }

      // pathSegments from Uri.pathSegments are already decoded, so do NOT call Uri.decodeComponent
      // again here, otherwise any literal '%' in the segment will trigger an
      // "Illegal percent encoding" error.
      final userId = pathSegments[1];
      final filename = pathSegments.sublist(2).join(Platform.pathSeparator);

      // Get FileSystemService instance
      try {
        final fileSystemService = FileSystemService.instance;
        final dataRoot = fileSystemService.dataRoot;

        // build file path: {dataRoot}/workspace/_{userId}/Facts/assets/{filename}
        final workspacePath = path.join(dataRoot, 'workspace', '_$userId');
        final assetsPath = path.join(workspacePath, 'Facts', 'assets');
        final filePath = path.join(assetsPath, filename);
        return filePath;
      } catch (e) {
        // FileSystemService not initialized or other error, return null
        _logger.info(
          'LocalImage._parseLocalFilePath: FileSystemService failed for url=$url, error=$e',
        );
        return null;
      }
    } catch (e) {
      _logger.info(
        'LocalImage._parseLocalFilePath: parse failed for url=$url, error=$e',
      );
      return null;
    }
  }

  /// Get ImageProvider (for DecorationImage, CircleAvatar, etc.)
  static ImageProvider provider(String url,
      {Duration? timeout,
      int maxSide = ImagePreviewCacheService.maxPreviewSide}) {
    // try parse local file path (from http://127.0.0.1 URL)
    final localFilePath = _parseLocalFilePath(url);

    // check if local file path
    final isLocalFile = localFilePath != null || !url.startsWith('http');

    if (isLocalFile) {
      final filePath = localFilePath ?? url;
      return SafeLocalFileImage(File(filePath), maxSide: maxSide);
    } else {
      return TimeoutNetworkImage(
        url,
        timeout: timeout ?? const Duration(seconds: 20),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.constrainWidth(width ?? double.infinity);
      final h = constraints.constrainHeight(height ?? double.infinity);
      final side = math.max(cacheWidth ?? localImageDecodePixels(w, dpr) ?? 0,
          cacheHeight ?? localImageDecodePixels(h, dpr) ?? 0);
      // Nearby layouts (including intermediate animation frames) reuse a file.
      final pixels = side == 0
          ? ImagePreviewCacheService.maxPreviewSide
          : ImagePreviewCacheService.displayBucket(side);
      return _LocalImageView(options: this, pixels: pixels);
    });
  }

  /// Extract width/height from URL in _1920x1080 format; ignore suffix like _max768.jpg
  static Size? extractDimensionsFromUrl(String url) {
    // match _1920x1080_ followed by any chars or .png etc.
    final regex = RegExp(r'_(\d+)x(\d+)(?:_|\[|\.|$)');
    final match = regex.firstMatch(url);
    if (match != null) {
      final width = double.tryParse(match.group(1)!);
      final height = double.tryParse(match.group(2)!);
      if (width != null && height != null && height > 0) {
        return Size(width, height);
      }
    }
    return null;
  }
}

class _LocalImageView extends StatefulWidget {
  const _LocalImageView({required this.options, required this.pixels});
  final LocalImage options;
  final int pixels;

  @override
  State<_LocalImageView> createState() => _LocalImageState();
}

class _LocalImageState extends State<_LocalImageView> {
  LocalImage get options => widget.options;
  File? _imageFile;
  bool _isLoading = true; // preload state for local images only
  int _loadGeneration = 0;
  bool _previewUnavailable = false;
  String? _previewUnavailableReason;

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  @override
  void didUpdateWidget(covariant _LocalImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pixels != widget.pixels ||
        oldWidget.options.url != options.url ||
        oldWidget.options.previewCacheService != options.previewCacheService) {
      _loadImage();
    }
  }

  Future<void> _loadImage() async {
    final watch = Stopwatch()..start();
    final generation = ++_loadGeneration;
    bool isCurrent() => mounted && generation == _loadGeneration;
    setState(() {
      _isLoading = _imageFile == null || !options.gaplessPlayback;
      _previewUnavailable = false;
      _previewUnavailableReason = null;
    });

    if (options.url.isEmpty) {
      if (isCurrent()) {
        setState(() {
          _imageFile = null;
          _isLoading = false;
          _previewUnavailable = false;
          _previewUnavailableReason = null;
        });
      }
      return;
    }

    final localFilePath = LocalImage._parseLocalFilePath(options.url);
    final isLocalFile =
        localFilePath != null || !options.url.startsWith('http');
    final originalPath = localFilePath ?? options.url;

    try {
      final preview = await (options.previewCacheService ??
              ImagePreviewCacheService.instance)
          .getOrCreatePreview(
        source: originalPath,
        maxSide: widget.pixels,
        isLocalFile: isLocalFile,
      );

      if (isCurrent()) {
        _logger.info(
            'Preview ready for image: $originalPath (cacheHit: ${preview.cacheHit}, elapsed: ${watch.elapsedMilliseconds}ms)');
        setState(() {
          _imageFile = preview.file;
          _isLoading = false;
        });
      }
    } on ImagePreviewUnavailable catch (e) {
      _logger.warning('Image preview unavailable for $originalPath: $e');
      if (isCurrent()) {
        setState(() {
          _imageFile = null;
          _isLoading = false;
          _previewUnavailable = true;
          _previewUnavailableReason = e.reason;
        });
      }
    } catch (e) {
      _logger.severe('LocalImage processing error for image: $originalPath', e);
      if (isCurrent()) {
        setState(() {
          _imageFile = null;
          _isLoading = false;
          _previewUnavailable = true;
          _previewUnavailableReason = 'safe preview generation failed';
        });
      }
    }
  }

  /// Build skeleton placeholder
  Widget _buildSkeleton() {
    Widget skeleton = Shimmer.fromColors(
      baseColor: Colors.grey[300]!,
      highlightColor: Colors.grey[100]!,
      child: Container(
        width: options.width ?? double.infinity,
        height: options.height ?? double.infinity,
        color: Colors.white,
      ),
    );

    // if width/height specified, return as-is (externally constrained)
    if (options.width != null && options.height != null) {
      return skeleton;
    }

    // try infer aspect ratio from filename
    final Size? dims = LocalImage.extractDimensionsFromUrl(options.url);
    if (dims != null && dims.height > 0) {
      return AspectRatio(
        aspectRatio: dims.width / dims.height,
        child: skeleton,
      );
    }

    return skeleton;
  }

  Widget _buildPreviewUnavailable() {
    if (options.errorBuilder != null) {
      return options.errorBuilder!(
        context,
        Exception(_previewUnavailableReason ?? 'Image preview unavailable'),
        StackTrace.current,
      );
    }

    return Container(
      width: options.width ?? double.infinity,
      height: options.height ?? double.infinity,
      color: Colors.grey[100],
      alignment: Alignment.center,
      child: Icon(
        Icons.image_not_supported_outlined,
        color: Colors.grey[500],
        size: 28,
      ),
    );
  }

  /// Wrap user frameBuilder or provide default skeleton
  Widget Function(BuildContext, Widget, int?, bool)? _getFrameBuilder() {
    if (options.frameBuilder != null) return options.frameBuilder;

    // default: show skeleton until first frame loaded
    return (
      BuildContext context,
      Widget child,
      int? frame,
      bool wasSynchronouslyLoaded,
    ) {
      if (wasSynchronouslyLoaded || frame != null) {
        return child;
      }
      return _buildSkeleton();
    };
  }

  @override
  Widget build(BuildContext context) {
    if (options.url.isEmpty) {
      if (options.errorBuilder != null) {
        return options.errorBuilder!(
          context,
          Exception('Image url is empty'),
          StackTrace.current,
        );
      }
      return const Center(child: Icon(Icons.broken_image, color: Colors.grey));
    }

    if (_isLoading) {
      // while loading or checking cache, show skeleton
      return _buildSkeleton();
    }

    if (_previewUnavailable) {
      return _buildPreviewUnavailable();
    }

    final file = _imageFile!;
    // The disk thumbnail already bounds the decode. A second resize to the
    // widget box can discard pixels that BoxFit.cover needs when it crops.
    return Image(
      image: FileImage(file),
      fit: options.fit,
      width: options.width,
      height: options.height,
      alignment: options.alignment,
      repeat: options.repeat,
      centerSlice: options.centerSlice,
      matchTextDirection: options.matchTextDirection,
      gaplessPlayback: options.gaplessPlayback,
      isAntiAlias: options.isAntiAlias,
      filterQuality: options.filterQuality,
      errorBuilder: (context, error, stackTrace) {
        _logger.severe(
            'Failed to load image preview: ${file.path}', error, stackTrace);
        return options.errorBuilder?.call(context, error, stackTrace) ??
            const Center(child: Icon(Icons.broken_image, color: Colors.grey));
      },
      frameBuilder: _getFrameBuilder(),
      semanticLabel: options.semanticLabel,
      excludeFromSemantics: options.excludeFromSemantics,
      color: options.color,
      colorBlendMode: options.colorBlendMode,
    );
  }
}

/// Defers local file inspection until resolution, without synchronous disk reads
/// during widget build. Unsafe/missing files retain the transparent placeholder.
class SafeLocalFileImage extends ImageProvider<SafeLocalFileImage> {
  const SafeLocalFileImage(this.file,
      {this.maxSide = ImagePreviewCacheService.maxPreviewSide});
  final int maxSide;
  final File file;

  @override
  Future<SafeLocalFileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          SafeLocalFileImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
          codec: _load(decode), scale: 1, debugLabel: file.path);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      final preview = await ImagePreviewCacheService.instance
          .getOrCreatePreview(
              source: file.path, isLocalFile: true, maxSide: maxSide);
      return await decode(
          await ui.ImmutableBuffer.fromFilePath(preview.file.path));
    } on ImagePreviewUnavailable {
      return decode(await ui.ImmutableBuffer.fromUint8List(_transparentPng));
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SafeLocalFileImage &&
      other.file.path == file.path &&
      other.maxSide == maxSide;
  @override
  int get hashCode => Object.hash(SafeLocalFileImage, file.path, maxSide);
}

/// Remote [ImageProvider] with a download timeout so a bad URL cannot hang
/// [DecorationImage] / [CircleAvatar] the way [NetworkImage] can.
class TimeoutNetworkImage extends ImageProvider<TimeoutNetworkImage> {
  const TimeoutNetworkImage(
    this.url, {
    this.scale = 1.0,
    this.timeout = const Duration(seconds: 20),
  });

  final String url;
  final double scale;
  final Duration timeout;

  @override
  Future<TimeoutNetworkImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<TimeoutNetworkImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    TimeoutNetworkImage key,
    ImageDecoderCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();

    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, chunkEvents, decode),
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<TimeoutNetworkImage>('Image key', key),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    TimeoutNetworkImage key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    assert(key == this);

    final uri = Uri.parse(key.url);
    final stopwatch = Stopwatch()..start();
    final client = HttpClient()
      ..connectionTimeout = key.timeout
      ..idleTimeout = key.timeout;

    Duration remainingTimeout() {
      final remaining = key.timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException(
          'Timed out loading network image after ${key.timeout}: $uri',
          key.timeout,
        );
      }
      return remaining;
    }

    try {
      final request = await client.getUrl(uri).timeout(remainingTimeout());
      final response = await request.close().timeout(remainingTimeout());
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().timeout(remainingTimeout());
        throw NetworkImageLoadException(
          statusCode: response.statusCode,
          uri: uri,
        );
      }

      final bytes = await consolidateHttpClientResponseBytes(
        response,
        onBytesReceived: (int cumulative, int? total) {
          chunkEvents.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: cumulative,
              expectedTotalBytes: total,
            ),
          );
        },
      ).timeout(remainingTimeout());

      if (bytes.isEmpty) {
        throw Exception('TimeoutNetworkImage is an empty file: $uri');
      }

      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (error) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      rethrow;
    } finally {
      chunkEvents.close();
      client.close(force: true);
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is TimeoutNetworkImage &&
        other.url == url &&
        other.scale == scale &&
        other.timeout == timeout;
  }

  @override
  int get hashCode => Object.hash(url, scale, timeout);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'TimeoutNetworkImage')}("$url", scale: ${scale.toStringAsFixed(1)}, timeout: $timeout)';
}
