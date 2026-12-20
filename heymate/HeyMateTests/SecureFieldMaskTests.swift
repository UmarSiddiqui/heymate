//
//  SecureFieldMaskTests.swift
//  HeyMateTests
//
//  A focused password field is blacked out of every screenshot. These lock
//  where the black box lands and that nothing is sent unmasked.
//

import CoreGraphics
import Testing
@testable import HeyMate

struct SecureFieldMaskTests {

    // A 1000 x 500 point display captured at 2000 x 1000 pixels.
    private let display = CGRect(x: 0, y: 0, width: 1000, height: 500)
    private let imageSize = CGSize(width: 2000, height: 1000)

    @Test func fieldMapsToTopLeftPixels() {
        // 200 x 30 points, its top edge 100 points below the top of the screen.
        let field = CGRect(x: 100, y: 370, width: 200, height: 30)
        let rect = SecureFieldMask.pixelRect(of: field, in: display, imageSize: imageSize, padding: 0)
        #expect(rect == CGRect(x: 200, y: 200, width: 400, height: 60))
    }

    @Test func paddingGrowsTheBox() {
        let field = CGRect(x: 100, y: 370, width: 200, height: 30)
        let rect = SecureFieldMask.pixelRect(of: field, in: display, imageSize: imageSize, padding: 6)
        #expect(rect == CGRect(x: 188, y: 188, width: 424, height: 84))
    }

    @Test func fieldOnAnotherDisplayIsIgnored() {
        let field = CGRect(x: 1500, y: 100, width: 200, height: 30)
        #expect(SecureFieldMask.pixelRect(of: field, in: display, imageSize: imageSize) == nil)
    }

    @Test func fieldAtTheEdgeIsClipped() {
        let field = CGRect(x: -50, y: 480, width: 100, height: 40)
        let rect = SecureFieldMask.pixelRect(of: field, in: display, imageSize: imageSize, padding: 0)
        #expect(rect == CGRect(x: 0, y: 0, width: 100, height: 40))
    }

    @Test func windowCaptureUsesTheWindowsOwnFrame() {
        // A focused-window capture: 800 x 600 window at (300, 200), 1:1 pixels.
        let window = CGRect(x: 300, y: 200, width: 800, height: 600)
        let field = CGRect(x: 400, y: 700, width: 100, height: 20)
        let rect = SecureFieldMask.pixelRect(of: field, in: window, imageSize: window.size, padding: 0)
        #expect(rect == CGRect(x: 100, y: 80, width: 100, height: 20))
    }

    @Test func maskingFillsTheFieldBlack() throws {
        let image = try #require(Self.whiteImage(width: 100, height: 50))
        let frame = CGRect(x: 0, y: 0, width: 100, height: 50)
        // Top-left 20 x 10 points of the screen.
        let field = CGRect(x: 0, y: 40, width: 20, height: 10)
        let masked = try #require(SecureFieldMask.masking(image, checks: [.field(field)], captureFrame: frame))
        #expect(Self.brightness(of: masked, x: 5, y: 5) == 0)
        #expect(Self.brightness(of: masked, x: 60, y: 30) == 255)
    }

    @Test func unknownFrameBlacksOutEverything() throws {
        let image = try #require(Self.whiteImage(width: 40, height: 40))
        let masked = try #require(SecureFieldMask.masking(image, checks: [.noField, .unknownFrame],
                                                          captureFrame: CGRect(x: 0, y: 0, width: 40, height: 40)))
        #expect(Self.brightness(of: masked, x: 20, y: 20) == 0)
    }

    @Test func nothingFocusedLeavesTheImageAlone() throws {
        let image = try #require(Self.whiteImage(width: 10, height: 10))
        let result = SecureFieldMask.masking(image, checks: [.noField, .noField], captureFrame: CGRect(x: 0, y: 0, width: 10, height: 10))
        #expect(result === image)
    }

    // MARK: - Helpers

    private static func whiteImage(width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Red channel at a top-left pixel.
    private static func brightness(of image: CGImage, x: Int, y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return pixel[0]
    }
}
