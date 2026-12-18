@testable import StupidChatKit
import UIKit
import XCTest

@MainActor
final class ChatImageEditorTests: XCTestCase {
    func testCropOnScreenMapsToThePhotosPixels() {
        let rect = ChatImageEditor.pixelRect(
            crop: CGRect(x: 60, y: 45, width: 100, height: 50),
            imageFrame: CGRect(x: 10, y: 20, width: 200, height: 100),
            imageSize: CGSize(width: 2000, height: 1000),
        )
        XCTAssertEqual(rect, CGRect(x: 500, y: 250, width: 1000, height: 500))
    }

    func testCropStaysWithinThePhoto() {
        let rect = ChatImageEditor.pixelRect(
            crop: CGRect(x: 0, y: 0, width: 300, height: 300),
            imageFrame: CGRect(x: 10, y: 10, width: 100, height: 100),
            imageSize: CGSize(width: 400, height: 400),
        )
        XCTAssertEqual(rect, CGRect(x: 0, y: 0, width: 400, height: 400))
    }

    func testRotatingLeftTurnsTheCropWithThePhoto() {
        // The top-left quarter of a photo ends up in its bottom-left once it turns counterclockwise.
        XCTAssertEqual(
            ChatImageEditor.rotatedLeft(CGRect(x: 0, y: 0, width: 0.5, height: 0.5)),
            CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5),
        )
        XCTAssertEqual(
            ChatImageEditor.rotatedLeft(CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.6)),
            CGRect(x: 0.2, y: 0.6, width: 0.6, height: 0.3),
        )
    }

    func testPinchingZoomsAboutThePinch() {
        let base = CGRect(x: 0, y: 0, width: 100, height: 100)
        let frame = ChatImageEditor.zoomed(base, base: base, by: 2, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 50, y: 50), keeping: base)
        XCTAssertEqual(frame, CGRect(x: -50, y: -50, width: 200, height: 200))
    }

    func testZoomStaysBetweenTheCropAndEightTimes() {
        let base = CGRect(x: 0, y: 0, width: 100, height: 100)
        let crop = CGRect(x: 0, y: 0, width: 150, height: 50)
        let start = CGRect(x: 0, y: 0, width: 200, height: 200)
        // Pinching out can't shrink the photo past covering the crop.
        XCTAssertEqual(ChatImageEditor.zoomed(start, base: base, by: 0.1, from: .zero, to: .zero, keeping: crop).width, 150)
        XCTAssertEqual(ChatImageEditor.zoomed(start, base: base, by: 100, from: .zero, to: .zero, keeping: crop).width, 800)
    }

    func testMovedPhotoStillCoversTheCrop() {
        let crop = CGRect(x: 20, y: 20, width: 50, height: 50)
        XCTAssertEqual(
            ChatImageEditor.clamped(CGRect(x: 40, y: -200, width: 200, height: 200), covering: crop),
            CGRect(x: 20, y: -130, width: 200, height: 200),
        )
    }

    func testUprightUsesOnePointPerPixel() {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 20), format: format).image { _ in }
        let upright = ChatImageEditor.upright(image)
        XCTAssertEqual(upright.size, CGSize(width: 30, height: 60))
        XCTAssertEqual(upright.scale, 1)
    }
}
