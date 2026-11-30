import Flutter
import UIKit
import XCTest
import ImageIO
import UniformTypeIdentifiers
import PhotosUI
@testable import Runner

class RunnerTests: XCTestCase {

  func testPhotoThumbnailAppliesOrientationAndBoundsTheLongEdge() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appendingPathComponent("camera.jpg")
    let preview = dir.appendingPathComponent("cache.thumb")
    let context = try XCTUnwrap(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let pixels = try XCTUnwrap(context.makeImage())
    let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(original as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, pixels, [kCGImagePropertyOrientation: 6] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    let originalBytes = try Data(contentsOf: original)
    XCTAssertTrue(ImageThumbnailChannelHandler.create(from: original, to: preview, maxSide: 64, quality: 0.8))
    let src = try XCTUnwrap(CGImageSourceCreateWithURL(preview as CFURL, nil))
    let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    XCTAssertEqual(result.width, 48)
    XCTAssertEqual(result.height, 64)
    XCTAssertEqual(try Data(contentsOf: original), originalBytes)
  }

  @MainActor
  func testPickerScrollCannotDismissASheet() {
    let picker = PhotoPickerChannelHandler.makePicker(maxAssets: 9)
    XCTAssertEqual(picker.modalPresentationStyle, .fullScreen)
    XCTAssertTrue(picker.isModalInPresentation)
    XCTAssertEqual(picker.configuration.selectionLimit, 9)
    XCTAssertEqual(picker.configuration.preferredAssetRepresentationMode, .current)
  }

  @MainActor
  func testGestureDismissalCompletesOnceAndNextPickerCanFinish() {
    let handler = PhotoPickerChannelHandler()
    let first = PhotoPickerChannelHandler.makePicker(maxAssets: 9)
    var firstResults = 0
    handler.beginPresentation(first) { value in
      XCTAssertEqual((value as? [[String: Any]])?.count, 0)
      firstResults += 1
    }
    let firstPresentation = UIPresentationController(presentedViewController: first, presenting: UIViewController())
    handler.presentationControllerDidDismiss(firstPresentation)
    handler.presentationControllerDidDismiss(firstPresentation)
    XCTAssertEqual(firstResults, 1)

    let second = PhotoPickerChannelHandler.makePicker(maxAssets: 9)
    var secondResults = 0
    handler.beginPresentation(second) { _ in secondResults += 1 }
    // A late callback from the old presentation must not close the new one.
    handler.presentationControllerDidDismiss(firstPresentation)
    XCTAssertEqual(secondResults, 0)
    let secondPresentation = UIPresentationController(presentedViewController: second, presenting: UIViewController())
    handler.presentationControllerDidDismiss(secondPresentation)
    XCTAssertEqual(secondResults, 1)
  }

}
