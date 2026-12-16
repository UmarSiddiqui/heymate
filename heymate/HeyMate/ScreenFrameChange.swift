//
//  ScreenFrameChange.swift
//  HeyMate
//
//  Tells whether a new screen picture shows anything the AI hasn't
//  already seen, so a follow-up into a running turn doesn't send the same
//  picture again.
//
//  The check is strict on purpose. Both pictures are compared pixel by
//  pixel in grey at up to 1600 pixels wide (about what the AI sees). Any
//  pixel whose brightness moved by more than 16 out of 255 counts as a
//  change, so a new line of text, a dialog, a changed menu-bar clock or a
//  blinking text cursor all count. Only a picture that is the same, apart
//  from tiny compression noise, is treated as unchanged.
//

import CoreGraphics
import Foundation
import ImageIO

/// A small grey copy of one screen picture, for comparing.
nonisolated struct ScreenFrameFingerprint: Sendable, Equatable {
    /// Which display or window the picture is of, and at what size. Two
    /// pictures with different keys are never compared.
    let key: String
    let width: Int
    let height: Int
    let pixels: [UInt8]
}

nonisolated enum ScreenFrameChange {
    /// Widest grey copy kept, in pixels.
    static let maximumWidth = 1600
    /// Brightness change (out of 255) above which a pixel counts as changed.
    static let pixelTolerance: UInt8 = 16
    /// `defaults write <bundle> heymate.talk.resendUnchangedScreens -bool YES`
    /// sends every picture again, for comparison.
    static let resendUnchangedKey = "heymate.talk.resendUnchangedScreens"

    /// True when `new` shows anything `old` didn't.
    static func differs(_ old: ScreenFrameFingerprint, _ new: ScreenFrameFingerprint) -> Bool {
        guard old.key == new.key, old.width == new.width, old.height == new.height,
              old.pixels.count == new.pixels.count else { return true }
        for index in old.pixels.indices {
            let a = old.pixels[index], b = new.pixels[index]
            if (a > b ? a - b : b - a) > pixelTolerance { return true }
        }
        return false
    }

    /// True only when both pictures exist and nothing in them differs.
    /// A missing picture on either side counts as changed.
    static func isUnchanged(_ new: ScreenFrameFingerprint?, comparedWith old: ScreenFrameFingerprint?) -> Bool {
        guard let new, let old else { return false }
        return !differs(old, new)
    }

    /// The key for one capture: its display (or window) and its size.
    static func key(for snapshot: ScreenSnapshot) -> String {
        let display = snapshot.displayID.map(String.init) ?? snapshot.label
        let window = snapshot.sourceWindowID.map { "/window \($0)" } ?? ""
        return "\(display)\(window) \(snapshot.screenshotWidthInPixels)x\(snapshot.screenshotHeightInPixels)"
    }

    static func fingerprint(of snapshot: ScreenSnapshot) -> ScreenFrameFingerprint? {
        fingerprint(imageData: snapshot.imageData, key: key(for: snapshot))
    }

    /// Decodes the picture and draws it in grey, scaled down to at most
    /// `maximumWidth`. Nil when the data isn't a picture.
    static func fingerprint(imageData: Data, key: String) -> ScreenFrameFingerprint? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return fingerprint(of: image, key: key)
    }

    static func fingerprint(of image: CGImage, key: String) -> ScreenFrameFingerprint? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, Double(maximumWidth) / Double(image.width))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return ScreenFrameFingerprint(key: key, width: width, height: height, pixels: pixels)
    }
}
