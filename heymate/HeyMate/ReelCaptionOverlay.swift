//
//  ReelCaptionOverlay.swift
//  HeyMate
//
//  Draws the reel caption (ReelCaption.swift) in the lower third of the
//  cursor's screen: one chunk at a time, popping in with a slight tilt, the
//  word being said in the accent colour. Moves up when the control HeyMate
//  is pointing at sits in that band.
//

import SwiftUI

struct ReelCaptionOverlay: View {
    @ObservedObject var player: ReelCaptionPlayer
    let screenSize: CGSize
    let accent: Color
    /// The spot being pointed at, in this screen's top-left coordinates.
    var avoiding: CGPoint?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let keyYellow = Color(red: 0.98, green: 0.80, blue: 0.08)
    static let inkRed = Color(red: 0.96, green: 0.25, blue: 0.37)

    private var fontSize: CGFloat { min(76, max(40, screenSize.width * 0.045)) }

    var body: some View {
        ZStack {
            if let chunk = player.chunk {
                words(chunk)
                    .rotationEffect(.degrees(reduceMotion ? 0 : (chunk.serial.isMultiple(of: 2) ? -2 : 1.5)))
                    .id(chunk.serial)
                    // A hard cut out, a pop in: the old chunk never lingers under the new one.
                    .transition(.asymmetric(
                        insertion: reduceMotion ? .opacity : .scale(scale: 0.55).combined(with: .opacity),
                        removal: .identity))
                    .frame(maxWidth: screenSize.width * 0.9)
                    .position(x: screenSize.width / 2, y: bandY)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.26, dampingFraction: 0.55),
                   value: player.chunk?.serial)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Lower third; above the pointed control when it sits there.
    private var bandY: CGFloat {
        let band = screenSize.height * 0.74
        if let spot = avoiding, abs(spot.y - band) < fontSize * 1.8, abs(spot.x - screenSize.width / 2) < screenSize.width * 0.4 {
            return max(fontSize * 1.5, spot.y - fontSize * 2.2)
        }
        return band
    }

    @ViewBuilder
    private func words(_ chunk: ReelCaptionPlayer.Chunk) -> some View {
        HStack(spacing: fontSize * 0.38) {
            ForEach(Array(chunk.words.enumerated()), id: \.offset) { index, word in
                let heard = index < chunk.spoken
                let active = index == chunk.spoken - 1
                switch player.style {
                case .ink:
                    InkWord(text: word.text, circled: word.isKey && heard, size: fontSize * 1.3, reduceMotion: reduceMotion)
                default:
                    PunchWord(text: word.text, block: word.isKey && heard, active: active, size: fontSize, accent: accent)
                }
            }
        }
        .fixedSize()
    }
}

/// Outlined heavy capitals; a key word sits on a yellow block instead.
private struct PunchWord: View {
    let text: String
    let block: Bool
    let active: Bool
    let size: CGFloat
    let accent: Color

    var body: some View {
        let label = Text(text.uppercased()).font(.system(size: size, weight: .black))
        Group {
            if block {
                label
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, size * 0.2)
                    .padding(.vertical, size * 0.04)
                    .background(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous).fill(ReelCaptionOverlay.keyYellow))
                    .shadow(color: .black.opacity(0.85), radius: 0, y: size * 0.08)
            } else {
                ZStack {
                    // An outline from copies around the word: readable on any screen.
                    ForEach(0..<12, id: \.self) { step in
                        let angle = Double(step) / 12 * 2 * .pi
                        label.foregroundStyle(Color.black)
                            .offset(x: cos(angle) * size * 0.07, y: sin(angle) * size * 0.07)
                    }
                    label.foregroundStyle(active ? accent : .white)
                }
                .shadow(color: .black.opacity(0.85), radius: 0, y: size * 0.08)
                .shadow(color: .black.opacity(0.5), radius: size * 0.3, y: size * 0.16)
            }
        }
        // The word being said grows; its neighbours make room instead of being overlapped.
        .scaleEffect(active ? 1.12 : 1)
        .padding(.horizontal, active ? size * 0.22 : 0)
        .animation(.spring(response: 0.18, dampingFraction: 0.5), value: active)
    }
}

/// Marker handwriting; the pen loops a key word as it is said.
private struct InkWord: View {
    let text: String
    let circled: Bool
    let size: CGFloat
    let reduceMotion: Bool
    @State private var drawn: CGFloat = 0

    var body: some View {
        let label = Text(text).font(DrawingHand.font(size: size))
        ZStack {
            // A thin dark edge keeps white ink readable on a white page.
            ForEach(0..<8, id: \.self) { step in
                let angle = Double(step) / 8 * 2 * .pi
                label.foregroundStyle(Color.black.opacity(0.85))
                    .offset(x: cos(angle) * size * 0.04, y: sin(angle) * size * 0.04)
            }
            label.foregroundStyle(.white)
        }
            .shadow(color: .black.opacity(0.75), radius: 0, y: size * 0.05)
            .shadow(color: .black.opacity(0.6), radius: size * 0.2, y: size * 0.1)
            .overlay {
                if circled {
                    InkLoop()
                        .trim(from: 0, to: drawn)
                        .stroke(ReelCaptionOverlay.inkRed, style: StrokeStyle(lineWidth: max(3, size * 0.06), lineCap: .round, lineJoin: .round))
                        .padding(.horizontal, -size * 0.25)
                        .padding(.vertical, -size * 0.12)
                        .onAppear {
                            if reduceMotion { drawn = 1 } else { withAnimation(.easeOut(duration: 0.45)) { drawn = 1 } }
                        }
                }
            }
    }
}

/// A hand-drawn loop that overshoots its start, like a quick pen circle.
private struct InkLoop: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x / 120, y: rect.minY + rect.height * y / 60)
        }
        var path = Path()
        path.move(to: point(60, 4))
        path.addCurve(to: point(114, 34), control1: point(100, 3), control2: point(118, 18))
        path.addCurve(to: point(40, 55), control1: point(110, 52), control2: point(70, 58))
        path.addCurve(to: point(6, 26), control1: point(12, 52), control2: point(2, 40))
        path.addCurve(to: point(66, 7), control1: point(10, 12), control2: point(34, 5))
        return path
    }
}

/// The calm caption steps aside while a reel caption is on screen.
struct HiddenWhileReelCaption<Content: View>: View {
    @ObservedObject var player: ReelCaptionPlayer
    @ViewBuilder var content: () -> Content

    var body: some View {
        if !player.isShowing { content() }
    }
}
