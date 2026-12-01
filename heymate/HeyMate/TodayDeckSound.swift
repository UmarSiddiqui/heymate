//
//  TodayDeckSound.swift
//  HeyMate
//
//  Paper sounds for the Today deck, from HeyMate's own drawing set (Draw*
//  assets, synthesized by scripts/generate_ui_sounds.py --drawing). Each
//  gesture gets one short, quiet sound: dealing the cards, the plan sheet
//  sliding out or tucking back, the paper stretch on a click, and the three
//  decisions. Follows the app's sound switch, silent mode and quiet hours.
//

import AVFoundation
import AppKit

@MainActor
enum TodayDeckSound {
    case deal, stack, refresh, planOut, planIn, stretch, approve, adjust, dismiss

    private var asset: String {
        switch self {
        case .deal: "DrawWhoosh"
        case .stack: "DrawSlide"
        case .refresh: "DrawPop"
        case .planOut: "DrawPageTurn"
        case .planIn: "DrawSlide"
        case .stretch: "DrawPaperPlace"
        case .approve: "DrawStamp"
        case .adjust: "DrawPenFlick"
        case .dismiss: "DrawPageClear"
        }
    }

    /// Hover sounds sit well under anything else; decisions a touch louder.
    private var volume: Float {
        switch self {
        case .planOut, .planIn: 0.16
        case .stack, .refresh, .stretch: 0.22
        case .deal: 0.24
        case .approve, .adjust, .dismiss: 0.3
        }
    }

    private static var playing: [AVAudioPlayer] = []
    private static var cache: [String: Data] = [:]
    private static var lastPlayed: [String: TimeInterval] = [:]

    func play() {
        guard UISoundPlayer.shared.isSoundEnabled else { return }
        // Sweeping the pointer across the deck must not machine-gun the same sound.
        let now = ProcessInfo.processInfo.systemUptime
        if let last = Self.lastPlayed[asset], now - last < 0.12 { return }
        Self.lastPlayed[asset] = now
        Self.playing.removeAll { !$0.isPlaying }
        guard Self.playing.count < 6 else { return }
        let data = Self.cache[asset] ?? NSDataAsset(name: asset)?.data
        guard let data, let player = try? AVAudioPlayer(data: data) else {
            HeyMateLog.log("🔇 TodayDeckSound: missing sound asset \(asset)")
            return
        }
        Self.cache[asset] = data
        player.volume = volume
        player.play()
        Self.playing.append(player)
    }
}
