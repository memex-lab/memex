import Flutter
import ImageIO
import UniformTypeIdentifiers

/// Downsamples directly from a file, applying the camera's orientation before encoding.
enum ImageThumbnailChannelHandler {
    static func register(with messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "com.memexlab.memex/image_thumbnail", binaryMessenger: messenger)
        channel.setMethodCallHandler { call, reply in
            guard call.method == "create" else { reply(FlutterMethodNotImplemented); return }
            guard let args = call.arguments as? [String: Any],
                  let source = args["source"] as? String, let target = args["target"] as? String,
                  let side = args["maxSide"] as? Int, (1...4096).contains(side) else {
                reply(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid thumbnail request", details: nil))
                return
            }
            let quality = Double(args["quality"] as? Int ?? 80) / 100
            DispatchQueue.global(qos: .userInitiated).async {
                let success = autoreleasepool {
                    create(from: URL(fileURLWithPath: source), to: URL(fileURLWithPath: target), maxSide: side, quality: quality)
                }
                DispatchQueue.main.async { reply(success) }
            }
        }
    }

    static func create(from file: URL, to target: URL, maxSide: Int, quality: Double) -> Bool {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, options) else { return false }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as CFDictionary
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions) else { return false }
        let hasAlpha = [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(image.alphaInfo)
        let type: UTType = hasAlpha ? .png : .jpeg
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
