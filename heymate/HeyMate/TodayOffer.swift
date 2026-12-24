//
//  TodayOffer.swift
//  HeyMate
//
//  When a check-in finds new work and the notch home is closed, HeyMate
//  offers it from the notch: the day, "N things I can take off your plate",
//  a fan of the top cards, and two choices. "See all" opens the home with
//  the cards already dealt out; "Not now" folds the offer away. It leaves on
//  its own after a while unless the pointer is on it.
//

import AppKit
import SwiftUI

@MainActor
final class TodayOfferPresenter {
    private var panel: NSPanel?
    private var autoHide: Task<Void, Never>?
    private var isHovered = false
    private static let size = CGSize(width: 440, height: 268)
    private static let stays: Duration = .seconds(14)

    /// Set when a check-in filed ideas; the offer waits for the round to end.
    private(set) var isPending = false

    /// Holds the offer until `flush`, so mates checking in one after another
    /// make one offer with all their ideas, not one per mate.
    func queue() { isPending = true }

    func flush(companionManager: CompanionManager) {
        guard isPending else { return }
        isPending = false
        offer(companionManager: companionManager)
    }

    func offer(companionManager: CompanionManager) {
        guard companionManager.hasCompletedOnboarding,
              !companionManager.isNotchHomeOpen,
              !QuietPolicy.shouldSilenceAnnouncements() else { return }
        let active = Set(companionManager.mates.filter { !$0.archived }.map(\.id))
        let items = MateInboxItem.todayProposals(in: MateInboxStore.shared.items, for: active)
        guard !items.isEmpty, let screen = NSScreen.main else { return }

        let panel = panel ?? makePanel()
        self.panel = panel
        let view = TodayOfferView(
            items: Array(items.prefix(3)), count: items.count,
            ink: companionManager.themeColor,
            mates: companionManager.mates,
            onNotNow: { [weak self] in self?.dismiss() },
            onSeeAll: { [weak self, weak companionManager] in
                self?.dismiss()
                TodayDeckSound.deal.play()
                companionManager?.openTodaySpread()
            },
            onHover: { [weak self] inside in
                self?.isHovered = inside
                if !inside { self?.scheduleAutoHide() }
            })
        panel.contentView = NSHostingView(rootView: view.alwaysDarkSurface())
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        panel.setFrame(CGRect(x: screen.frame.midX - Self.size.width / 2, y: top - Self.size.height - 6,
                              width: Self.size.width, height: Self.size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        UISoundPlayer.shared.playDisclosure(.peek, isOpen: true)
        scheduleAutoHide()
    }

    func dismiss() {
        autoHide?.cancel()
        autoHide = nil
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        } completionHandler: { [weak panel] in
            MainThread.run { panel?.orderOut(nil) }
        }
    }

    private func scheduleAutoHide() {
        autoHide?.cancel()
        autoHide = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.stays)
            guard let self, !Task.isCancelled, !self.isHovered else { return }
            self.dismiss()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.title = "HeyMate Today"
        panel.appearance = NSAppearance(named: .darkAqua)
        return panel
    }
}

struct TodayOfferView: View {
    let items: [MateInboxItem]
    let count: Int
    let ink: Color
    let mates: [Mate]
    var onNotNow: () -> Void
    var onSeeAll: () -> Void
    var onHover: (Bool) -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private var day: String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        return formatter.string(from: Date()).uppercased()
    }

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 3) {
                Text(day)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(count == 1 ? SetupLocalization.text("1 thing I can take off your plate")
                     : SetupLocalization.format("%lld things I can take off your plate", count))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .padding(.top, 12)

            ZStack {
                ForEach(Array(items.enumerated().reversed()), id: \.element.id) { index, item in
                    miniCard(item)
                        .rotationEffect(.degrees(shown ? fanAngle(index) : 0))
                        .offset(x: shown ? fanOffset(index) : 0, y: shown ? CGFloat(abs(index - 1)) * 8 : -30)
                        .zIndex(index == 0 ? 3 : Double(2 - index))
                }
            }
            .frame(height: 118)

            HStack(spacing: 10) {
                Button(SetupLocalization.text("Not now"), action: onNotNow)
                    .buttonStyle(NotchHomePillStyle())
                    .keyboardShortcut(.cancelAction)
                Button(action: onSeeAll) {
                    Label(SetupLocalization.format("See all %lld", count), systemImage: "rectangle.stack.fill")
                }
                .dsCapsuleButtonStyle(.primary)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.black))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
        .scaleEffect(y: shown || reducesMotion ? 1 : 0.6, anchor: .top)
        .opacity(shown || reducesMotion ? 1 : 0)
        .onHover(perform: onHover)
        .onAppear {
            withAnimation(reducesMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78)) { shown = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SetupLocalization.format("%lld suggestions from your mates", count))
    }

    private func fanAngle(_ index: Int) -> Double { [0, -7, 7][min(index, 2)] }
    private func fanOffset(_ index: Int) -> CGFloat { [0, -116, 116][min(index, 2)] }

    private func miniCard(_ item: MateInboxItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if let mate = mates.first(where: { $0.id == item.mateID }) { MateFaceView(mate: mate, size: 12) }
                Text(item.proposal?.shortHeadline ?? item.proposal?.source ?? item.mateName).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(DS.Colors.paperInkSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(DS.Colors.paperStrip)
            HStack(alignment: .top, spacing: 6) {
                Text(item.proposal?.title ?? "")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.Colors.paperInk)
                    .lineLimit(4)
                Spacer(minLength: 0)
                if let proposal = item.proposal {
                    TodayProposalSketch(proposal: proposal, ink: ink).frame(width: 40, height: 34)
                }
            }
            .padding(8)
            Spacer(minLength: 0)
        }
        .frame(width: 176, height: 100)
        .background(PaperSurface(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
        .accessibilityHidden(true)
    }
}
