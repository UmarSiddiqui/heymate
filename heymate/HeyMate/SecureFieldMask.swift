//
//  SecureFieldMask.swift
//  HeyMate
//
//  Blacks out a focused password field in every screenshot before it is
//  encoded, so the image a model sees never shows one, even when the field
//  is on an ordinary web page in an app that isn't on the excluded list.
//
//  The field is found through Accessibility: the keyboard focus, when its
//  role or subrole says "secure" (the same test dictation uses to refuse
//  typing into it). Focus is read before and after the capture, and both
//  places are masked, so a field that took focus mid-capture is covered.
//  When a secure field is focused but its frame can't be read, the whole
//  image is blacked out rather than guessed at.
//
//  Written for HeyMate; the idea comes from Freefall's masking, no code
//  copied.
//

import AppKit
import ApplicationServices
import CoreGraphics

/// What the keyboard focus looked like at one moment.
nonisolated enum SecureFieldCheck: Equatable, Sendable {
    /// No secure field has focus, or Accessibility isn't granted.
    case noField
    /// A secure field has focus here, in AppKit global points.
    case field(CGRect)
    /// A secure field has focus but its frame couldn't be read.
    case unknownFrame
}

nonisolated enum SecureFieldMask {

    /// Points added on every side, so a focus ring or a reveal button stays
    /// covered too.
    static let padding: CGFloat = 6

    /// Reads the keyboard focus. Cheap enough to run around every capture.
    @MainActor
    static func check() -> SecureFieldCheck {
        guard AXIsProcessTrusted(), let element = DictationInserter.focusedSecureFieldElement() else { return .noField }
        guard let frame = appKitFrame(of: element) else { return .unknownFrame }
        return .field(frame)
    }

    /// The image with every masked place filled black, or nil when it has to
    /// be masked and could not be (the caller must then not send it).
    /// `captureFrame` is the part of the screen the image shows, in AppKit
    /// global points.
    static func masking(_ image: CGImage, checks: [SecureFieldCheck], captureFrame: CGRect) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        var wholeImage = false
        var rects: [CGRect] = []
        for check in checks {
            switch check {
            case .noField: continue
            case .unknownFrame: wholeImage = true
            case .field(let field):
                if let rect = pixelRect(of: field, in: captureFrame, imageSize: size) { rects.append(rect) }
            }
        }
        guard wholeImage || !rects.isEmpty else { return image }

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        if wholeImage {
            context.fill(CGRect(origin: .zero, size: size))
        } else {
            // The context's origin is bottom-left; the rects are top-left.
            for rect in rects {
                context.fill(CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height))
            }
        }
        return context.makeImage()
    }

    /// Where `field` falls in an image of `imageSize` pixels showing
    /// `captureFrame`, top-left origin, padded and clipped to the image.
    /// Nil when the field isn't in the image.
    static func pixelRect(of field: CGRect, in captureFrame: CGRect, imageSize: CGSize,
                          padding: CGFloat = padding) -> CGRect? {
        guard captureFrame.width > 0, captureFrame.height > 0, imageSize.width > 0, imageSize.height > 0 else { return nil }
        let padded = field.insetBy(dx: -padding, dy: -padding)
        guard padded.intersects(captureFrame) else { return nil }
        let scaleX = imageSize.width / captureFrame.width
        let scaleY = imageSize.height / captureFrame.height
        let rect = CGRect(x: (padded.minX - captureFrame.minX) * scaleX,
                          y: (captureFrame.maxY - padded.maxY) * scaleY,
                          width: padded.width * scaleX,
                          height: padded.height * scaleY).integral
        let clipped = rect.intersection(CGRect(origin: .zero, size: imageSize))
        return clipped.isNull || clipped.isEmpty ? nil : clipped
    }

    /// The element's frame in AppKit global points. Accessibility reports a
    /// top-left origin on the primary display.
    @MainActor
    private static func appKitFrame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        // Type IDs were checked above.
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0,
              let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: position.x, y: primary.frame.height - position.y - size.height,
                      width: size.width, height: size.height)
    }
}
