import AppKit
import SwiftUI
import Testing
@testable import HeyMate

/// Rendering smoke test: actual SwiftUI content, isolated preferences, no provider requests.
@MainActor
struct NotchVisualPreviewTests {
    @Test func fullChatWindowHasOneContinuousGradientWithoutTopRim() throws {
        let transition = NotchSurfaceTransitionModel()
        transition.showWithoutAnimation()
        let size = CGSize(width: 1000, height: 700)
        let bitmap = try render(NotchCompactChatCard(
            companionManager: CompanionManager(), occludedTopInset: 32,
            layoutSize: size, hardwareNotchWidth: 200,
            transitionModel: transition, isFullChat: true, onClose: {}
        ), name: "full-chat-neck", size: size)
        let scaleX = CGFloat(bitmap.pixelsWide) / size.width
        let scaleY = CGFloat(bitmap.pixelsHigh) / size.height
        func gray(_ x: CGFloat, _ y: CGFloat, width: Int = 16) throws -> CGFloat {
            let row = Int(y * scaleY)
            let start = Int((x - CGFloat(width) / 2) * scaleX)
            let end = Int((x + CGFloat(width) / 2) * scaleX)
            var sum: CGFloat = 0
            // Average across the film grain while keeping the shoulder sample one row high.
            for column in start..<end {
                let color = try #require(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB))
                sum += (color.redComponent + color.greenComponent + color.blueComponent) / 3
            }
            return sum / CGFloat(end - start)
        }
        let top = try gray(500, 4)
        let middle = try gray(980, 350)
        let bottom = try gray(980, 650)
        // Near-black top: only the faint sheen and film grain lift it.
        #expect(top < 0.08)
        #expect(middle > top + 0.005)
        // The floor stays near the redesigned #121212 stop.
        #expect(abs(bottom - CGFloat(18.0 / 255)) < 0.025)
        // Sidebar and conversation share the same global fade. The
        // conversation side carries the dotted canvas, which lifts its
        // average a little; a separate fade would differ far more.
        let railMiddle = try gray(8, 350, width: 8)
        #expect(abs(railMiddle - middle) < 0.02)
        // Top horizontal shoulder used to get a light 0.6 pt outline.
        let shoulder = try gray(200, 42, width: 80)
        let belowShoulder = try gray(200, 45, width: 80)
        #expect(abs(shoulder - belowShoulder) < 0.02)
    }

    @Test func usageRenders() throws {
        let suite = "notch-preview-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["codex", "claude", "cursor"], forKey: "heymate.notch.usageProviders.v1")
        for (index, provider) in [NotchUsageProvider.codex, .claude, .cursor].enumerated() {
            let reading = NotchUsageReading(windows: [
                NotchUsageWindow(id: "session", title: "Session", usedPercent: [32, 68, 14][index], resetsAt: Date().addingTimeInterval(3600)),
                NotchUsageWindow(id: "weekly", title: "Weekly", usedPercent: [61, 44, 27][index], resetsAt: Date().addingTimeInterval(86400))
            ], fetchedAt: Date())
            defaults.set(try JSONEncoder().encode(reading), forKey: "heymate.notch.usage.\(provider.rawValue)")
        }
        let store = NotchUsageStore(defaults: defaults)
        let manager = CompanionManager()
        for width in [CGFloat(440), CGFloat(600)] {
            try render(NotchUsageView(companionManager: manager, store: store), name: "usage-\(Int(width))", size: CGSize(width: width, height: 96))
            for provider in NotchUsageProvider.allCases {
                try render(NotchUsageView(companionManager: manager, store: store, initialProvider: provider), name: "usage-\(provider.rawValue)-\(Int(width))", size: CGSize(width: width, height: 96))
            }
        }
        try render(NotchCompactUsage(store: store), name: "idle-rings", size: CGSize(width: 73, height: 32))
        for width in [CGFloat(84), CGFloat(190)] {
            for tab in NotchExpandedTab.allCases {
                try render(NotchTabSwitcher(selectedTab: .constant(tab)), name: "tabs-\(tab.rawValue)-\(Int(width))", size: CGSize(width: width, height: 32))
            }
        }
    }

    @Test func homeKeepsUsageNavigationWhileKeyboardPermissionsAreMissing() async throws {
        let guide = PermissionGuide(statusProvider: { permission in
            permission != .accessibility
        })
        await guide.refresh()
        #expect(!guide.isGranted(.accessibility))
        let manager = CompanionManager()
        let previousOnboarding = UserDefaults.standard.object(forKey: "hasCompletedOnboarding")
        manager.hasCompletedOnboarding = true
        defer {
            if let previousOnboarding { UserDefaults.standard.set(previousOnboarding, forKey: "hasCompletedOnboarding") }
            else { UserDefaults.standard.removeObject(forKey: "hasCompletedOnboarding") }
        }
        for width in [CGFloat(440), CGFloat(600)] {
            let transition = NotchSurfaceTransitionModel()
            transition.showWithoutAnimation()
            let size = CGSize(width: width, height: 32 + (width == 440 ? 140 : 164))
            try render(NotchExpandedView(
                companionManager: manager,
                occludedTopInset: 32,
                layoutSize: size,
                hardwareNotchWidth: 220,
                transitionModel: transition,
                initialTab: .home,
                permissionGuide: guide,
                onClose: {}
            ), name: "home-permission-warning-\(Int(width))", size: size)
        }
    }

    @discardableResult
    private func render(_ content: some View, name: String, size: CGSize) throws -> NSBitmapImageRep {
        let view = NSHostingView(rootView: content.frame(width: size.width, height: size.height).background(Color.black).preferredColorScheme(.dark))
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(data.count > 1000)
        try data.write(to: URL(fileURLWithPath: "/tmp/heymate-notch-\(name).png"))
        return bitmap
    }
}
