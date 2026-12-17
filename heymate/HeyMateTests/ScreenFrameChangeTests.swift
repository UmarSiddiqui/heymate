//
//  ScreenFrameChangeTests.swift
//  HeyMateTests
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HeyMate

struct ScreenFrameChangeTests {
    /// A light "window" of the given size, with whatever `draw` adds, as a
    /// JPEG like the ones heyMate sends.
    private func screen(width: Int = 1280, height: Int = 800, _ draw: (CGContext) -> Void = { _ in }) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1))
        context.fill(CGRect(x: 40, y: height - 80, width: 600, height: 14))   // an existing line of text
        draw(context)
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func fingerprint(_ data: Data, key: String = "display 1") throws -> ScreenFrameFingerprint {
        try #require(ScreenFrameChange.fingerprint(imageData: data, key: key))
    }

    @Test func theSamePictureIsUnchanged() throws {
        let first = try fingerprint(screen())
        let second = try fingerprint(screen())
        #expect(!ScreenFrameChange.differs(first, second))
        #expect(ScreenFrameChange.isUnchanged(second, comparedWith: first))
    }

    @Test func aNewLineOfTextCountsAsAChange() throws {
        let before = try fingerprint(screen())
        // One short line of dark text-sized marks under the existing one.
        let after = try fingerprint(screen { context in
            context.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1))
            context.fill(CGRect(x: 40, y: 700, width: 120, height: 10))
        })
        #expect(ScreenFrameChange.differs(before, after))
    }

    @Test func aSingleWordCountsAsAChange() throws {
        let before = try fingerprint(screen())
        let after = try fingerprint(screen { context in
            context.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1))
            context.fill(CGRect(x: 660, y: 720, width: 24, height: 9))
        })
        #expect(ScreenFrameChange.differs(before, after))
    }

    @Test func aDialogCountsAsAChange() throws {
        let before = try fingerprint(screen())
        let after = try fingerprint(screen { context in
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 440, y: 300, width: 400, height: 200))
            context.setStrokeColor(CGColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 1))
            context.stroke(CGRect(x: 440, y: 300, width: 400, height: 200))
        })
        #expect(ScreenFrameChange.differs(before, after))
    }

    @Test func aFaintShiftBelowTheToleranceIsUnchanged() throws {
        let before = try fingerprint(screen())
        // A barely different background patch, well under 16 of 255.
        let after = try fingerprint(screen { context in
            context.setFillColor(CGColor(red: 0.94, green: 0.94, blue: 0.95, alpha: 1))
            context.fill(CGRect(x: 900, y: 100, width: 200, height: 200))
        })
        #expect(!ScreenFrameChange.differs(before, after))
    }

    @Test func anotherDisplayOrSizeIsNeverCompared() throws {
        let data = try screen()
        let first = try fingerprint(data, key: "display 1")
        let second = try fingerprint(data, key: "display 2")
        #expect(ScreenFrameChange.differs(first, second))
        let smaller = try fingerprint(screen(width: 1024, height: 640))
        #expect(ScreenFrameChange.differs(first, smaller))
    }

    @Test func aMissingPictureCountsAsChanged() throws {
        let known = try fingerprint(screen())
        #expect(!ScreenFrameChange.isUnchanged(nil, comparedWith: known))
        #expect(!ScreenFrameChange.isUnchanged(known, comparedWith: nil))
        #expect(ScreenFrameChange.fingerprint(imageData: Data("not a picture".utf8), key: "display 1") == nil)
    }

    @Test func wideScreensAreComparedAtUpTo1600PixelsWide() throws {
        let fingerprint = try fingerprint(screen(width: 3200, height: 2000))
        #expect(fingerprint.width == 1600)
        #expect(fingerprint.height == 1000)
    }
}
