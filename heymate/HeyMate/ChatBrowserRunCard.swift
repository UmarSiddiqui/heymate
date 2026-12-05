//
//  ChatBrowserRunCard.swift
//  HeyMate
//
//  The browser card in a chat. While a turn works in Chrome it is a live
//  stage: the latest picture of the page, one line saying what HeyMate just
//  did, the last few steps ticking past, the sites so far, and Take over and
//  Stop right there. When the turn ends it folds into one line ("Browsed 3
//  sites · 14 steps") that opens a filmstrip to look back through. A run
//  that ended on a sign-in page asks with buttons instead of waiting for the
//  user to type "done".
//

import AppKit
import SwiftUI

struct ChatBrowserRunCard: View {
    let run: ChatBrowserRun
    /// The newest run in this chat; only it offers sign-in buttons.
    var isLatest = false
    var onStop: () -> Void = {}
    var onTakeOver: () -> Void = {}
    var onReply: (String) -> Void = { _ in }
    /// The connected Chrome extension predates page pictures.
    var needsExtensionReload = false
    var onOpenExtensions: () -> Void = {}

    @State private var isExpanded = false
    @State private var selectedFrameID: UUID?
    @State private var answeredSignIn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if run.isLive { live } else { recap }
        }
        .frame(maxWidth: 600, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .stroke(run.isLive ? DS.Colors.success.opacity(0.35) : DS.Colors.borderSubtle, lineWidth: 1)
        )
        .animation(.easeOut(duration: 0.25), value: run.frames.count)
        .animation(.easeOut(duration: 0.25), value: run.isLive)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(run.isLive ? "Browsing: \(run.latest?.action ?? "")" : summary)
    }

    // MARK: Live

    private var live: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                LivePulse()
                Text("Browsing for you").font(DS.Fonts.headline).foregroundStyle(DS.Colors.textPrimary)
                Spacer(minLength: 6)
                TimelineView(.periodic(from: run.startedAt, by: 1)) { _ in
                    Text(Self.clock(run.duration)).font(DS.Fonts.numeric).foregroundStyle(DS.Colors.textTertiary)
                }
            }
            stage(frame: run.latest, image: run.latestImage, maxHeight: 280)
            if let latest = run.latest {
                Text(latest.action)
                    .font(DS.Fonts.bodyLarge.weight(.medium))
                    .foregroundStyle(latest.failed ? DS.Colors.warningText : DS.Colors.textPrimary)
                    .id(latest.id)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(run.frames.dropLast().suffix(3).reversed())) { frame in
                    stepRow(frame)
                }
            }
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(run.hosts.prefix(6), id: \.self) { SiteBadge(host: $0) }
                }
                Spacer(minLength: 6)
                Button("Take over", action: onTakeOver)
                    .dsCapsuleButtonStyle(.secondary, height: DS.ControlSize.small)
                    .help("Bring the tab to the front. HeyMate stops when you click or type on the page.")
                Button("Stop", action: onStop)
                    .dsCapsuleButtonStyle(.secondary, height: DS.ControlSize.small)
            }
        }
        .padding(12)
    }

    private func stepRow(_ frame: ChatBrowserFrame) -> some View {
        HStack(spacing: 8) {
            SiteBadge(host: frame.host, size: 14)
            Text(frame.action).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Image(systemName: frame.failed ? "xmark" : "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(frame.failed ? DS.Colors.warningText : DS.Colors.success)
        }
        .font(DS.Fonts.body)
        .foregroundStyle(DS.Colors.textSecondary)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: Recap

    private var summary: String {
        let sites = run.hosts.count
        let steps = run.frames.count
        return "Browsed \(sites) \(sites == 1 ? "site" : "sites") · \(steps) \(steps == 1 ? "step" : "steps") · \(Self.clock(run.duration))"
    }

    private var signInFrame: ChatBrowserFrame? {
        guard isLatest, !answeredSignIn, let last = run.latest, last.looksLikeSignIn else { return nil }
        return last
    }

    private var selectedFrame: ChatBrowserFrame? {
        run.frames.first { $0.id == selectedFrameID } ?? run.frames.last(where: { $0.image != nil }) ?? run.frames.last
    }

    private var recap: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Colors.success)
                    Text(summary).font(DS.Fonts.control).foregroundStyle(DS.Colors.textPrimary)
                    HStack(spacing: 3) { ForEach(run.hosts.prefix(5), id: \.self) { SiteBadge(host: $0, size: 14) } }
                    Spacer(minLength: 6)
                    Text(isExpanded ? "Hide" : "Look back").font(DS.Fonts.caption).foregroundStyle(DS.Colors.textTertiary)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.Colors.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel(isExpanded ? "Hide browser steps" : "Look back through browser steps")

            if let signInFrame { signInStrip(signInFrame) }

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(Array(run.frames.enumerated()), id: \.element.id) { index, frame in
                            thumbnail(frame, number: index + 1)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if let frame = selectedFrame {
                    stage(frame: frame, image: frame.image, maxHeight: 300)
                    Text(frame.action + (frame.title.isEmpty ? "" : " · " + frame.title))
                        .font(DS.Fonts.body).foregroundStyle(DS.Colors.textSecondary).lineLimit(2)
                }
            }
        }
        .padding(12)
    }

    private func thumbnail(_ frame: ChatBrowserFrame, number: Int) -> some View {
        let isSelected = frame.id == selectedFrame?.id
        return Button { selectedFrameID = frame.id } label: {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let image = frame.image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        ZStack {
                            DS.Colors.surface2
                            SiteBadge(host: frame.host, size: 18)
                        }
                    }
                }
                .frame(width: 108, height: 62)
                .clipped()
                Text("\(number)")
                    .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .padding(4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSelected ? DS.Colors.success : (frame.failed ? DS.Colors.warningText.opacity(0.6) : DS.Colors.borderSubtle),
                            lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(frame.action)
        .accessibilityLabel("Step \(number): \(frame.action)")
    }

    private func signInStrip(_ frame: ChatBrowserFrame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("\(frame.host.isEmpty ? "This site" : frame.host) needs you to sign in. The tab is open in Chrome; only you can enter your details.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "person.badge.key.fill")
            }
            .font(DS.Fonts.bodyLarge)
            .foregroundStyle(DS.Colors.warningText)
            HStack(spacing: 8) {
                Button("I've signed in") {
                    answeredSignIn = true
                    onReply("I've signed in. Carry on from where you stopped.")
                }
                .dsCapsuleButtonStyle(.primary, height: DS.ControlSize.small)
                Button("Skip this site") {
                    answeredSignIn = true
                    onReply("Skip \(frame.host.isEmpty ? "that site" : frame.host) and finish with what you have.")
                }
                .dsCapsuleButtonStyle(.secondary, height: DS.ControlSize.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Colors.warningText.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous).stroke(DS.Colors.warningText.opacity(0.3), lineWidth: 1))
    }

    // MARK: Stage

    private func stage(frame: ChatBrowserFrame?, image: NSImage?, maxHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(DS.Colors.textTertiary)
                Text(frame.map { $0.host.isEmpty ? $0.url : $0.host } ?? "Opening Chrome")
                    .font(DS.Fonts.caption.weight(.medium)).foregroundStyle(DS.Colors.textSecondary).lineLimit(1)
                if let title = frame?.title, !title.isEmpty {
                    Text(title).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textTertiary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(DS.Colors.surface2)
            ZStack {
                Color.black.opacity(0.35)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                } else {
                    VStack(spacing: 8) {
                        SiteBadge(host: frame?.host ?? "", size: 28)
                        if needsExtensionReload {
                            Text("To see pages here, reload HeyMate in Chrome's extensions page once.")
                                .font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                                .multilineTextAlignment(.center)
                            Button("Open Chrome extensions", action: onOpenExtensions)
                                .dsCapsuleButtonStyle(.secondary, height: DS.ControlSize.small)
                        } else {
                            Text(run.isLive ? "Waiting for the first picture" : "No picture for this step")
                                .font(DS.Fonts.caption).foregroundStyle(DS.Colors.textTertiary)
                        }
                    }
                    .padding(.vertical, 28)
                    .padding(.horizontal, 16)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(maxHeight: maxHeight)
            .animation(.easeInOut(duration: 0.3), value: image.map(ObjectIdentifier.init))
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous).stroke(DS.Colors.borderSubtle, lineWidth: 1))
        .accessibilityLabel(frame.map { "Picture of \($0.host)" } ?? "Browser picture")
    }

    static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

/// A site's first letter on a colour picked from its name, so the same site
/// always looks the same without fetching anything.
struct SiteBadge: View {
    let host: String
    var size: CGFloat = 18

    private static let palette: [Color] = [
        Color(hex: "#4285F4"), Color(hex: "#24292F"), Color(hex: "#01875F"), Color(hex: "#0A84FF"),
        Color(hex: "#E8710A"), Color(hex: "#7C3AED"), Color(hex: "#DB2777"), Color(hex: "#0891B2")
    ]

    /// "search.google.com" and "accounts.google.com" are both Google.
    private var name: Substring {
        let parts = host.split(separator: ".")
        return parts.count >= 2 ? parts[parts.count - 2] : parts.first ?? ""
    }

    private var letter: String {
        name.first.map { String($0).uppercased() } ?? "•"
    }

    private var color: Color {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Self.palette[sum % Self.palette.count]
    }

    var body: some View {
        Text(letter)
            .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(host.isEmpty ? DS.Colors.surface3 : color))
            .help(host)
            .accessibilityLabel(host)
    }
}

/// The green dot that says "this is happening now".
private struct LivePulse: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(DS.Colors.success)
            .frame(width: 8, height: 8)
            .background(
                Circle()
                    .stroke(DS.Colors.success.opacity(on ? 0 : 0.6), lineWidth: 2)
                    .scaleEffect(on ? 2.4 : 1)
            )
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { on = true }
            }
            .accessibilityHidden(true)
    }
}
