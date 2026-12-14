//
//  SettingsUtilitiesPanes.swift
//  HeyMate
//
//  Utilities: the small things HeyMate does around the notch that are not
//  a mate's work. One overview page with a card per utility, and a page per
//  utility with a live preview on top and its settings below.
//

import SwiftUI

// MARK: - Shared pieces

/// The dark stage a preview sits on, with a caption strip on top.
private struct UtilityStage<Content: View>: View {
    var caption: String
    var height: CGFloat? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Text(caption)
                .font(DS.Fonts.micro)
                .foregroundStyle(DS.Colors.textTertiary)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(Color.white.opacity(0.04))
                .overlay(alignment: .bottom) { Rectangle().fill(DS.Colors.hairline).frame(height: 1) }
            content()
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .padding(.bottom, 20)
        }
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.04), Color(white: 0.075)], startPoint: .top, endPoint: .bottom))
        )
        .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .stroke(DS.Colors.hairline, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }
}

/// The notch's black tab, drawn around whatever it holds.
private struct NotchTab<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(
                UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous)
                    .fill(Color.black)
            )
            .overlay(
                UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
    }
}

/// A big on/off for a whole utility, beside its title.
private struct UtilityPowerToggle: View {
    @Binding var isOn: Bool
    var name: String
    var body: some View {
        HStack(spacing: 8) {
            Text(isOn ? "On" : "Off").font(DS.Fonts.control).foregroundStyle(DS.Colors.textSecondary)
            Toggle(name, isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(DS.Colors.success)
        }
    }
}

/// The blob at the notch with its mouth chomping, and a file flying in.
struct FileShelfPreview: View {
    var scale: CGFloat = 1
    var showsFile = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let phase = reduceMotion ? 0.5 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
            let open = Self.mouthOpen(phase)
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(bottomLeadingRadius: 34 * scale, bottomTrailingRadius: 34 * scale, style: .continuous)
                    .fill(Color.black)
                    .frame(width: 150 * scale, height: 64 * scale)
                    .overlay(
                        Capsule().fill(DS.Colors.success)
                            .frame(width: 34 * scale, height: (8 + 16 * open) * scale)
                            .offset(y: 8 * scale)
                    )
                if showsFile {
                    file(phase: phase)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .accessibilityLabel("A file shaken, then swallowed by HeyMate at the notch")
    }

    static func mouthOpen(_ phase: Double) -> CGFloat {
        switch phase {
        case 0.35..<0.5: return CGFloat((phase - 0.35) / 0.15)
        case 0.5..<0.65: return CGFloat(1 - (phase - 0.5) / 0.15)
        default: return 0
        }
    }

    private func file(phase: Double) -> some View {
        // Shake in place, then fly up into the mouth and vanish.
        let shake = phase < 0.3 ? sin(phase * 60) * 8 : 0
        let fly = max(0, min(1, (phase - 0.3) / 0.25))
        let x = (60 + shake) * (1 - fly)
        let y = 140 * (1 - fly) + 10
        let size = 1 - 0.7 * fly
        return RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
            .fill(Color.white)
            .frame(width: 44 * scale, height: 54 * scale)
            .overlay(alignment: .bottomLeading) {
                Text("PDF").font(.system(size: 9 * scale, weight: .bold)).foregroundStyle(.red).padding(6 * scale)
            }
            .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            .scaleEffect(size)
            .rotationEffect(.degrees(shake))
            .opacity(phase > 0.6 ? 0 : 1)
            .offset(x: x * scale, y: y * scale)
    }
}

// MARK: - Overview

struct SettingsUtilitiesPane: View {
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var usage = NotchUsageStore.shared
    @AppStorage(DesktopSettingsTab.storageKey) private var selectedTabRawValue = DesktopSettingsTab.utilities.rawValue
    @AppStorage(FileDropMouthController.enabledKey) private var shakeOpensShelf = true

    private var usageOn: Binding<Bool> {
        Binding(get: { !usage.enabled.isEmpty }, set: { on in
            if on {
                for provider in usage.providers.prefix(3) where provider.isBuiltIn { usage.setEnabled(true, provider: provider) }
            } else {
                for provider in usage.enabled { usage.setEnabled(false, provider: provider) }
            }
        })
    }

    var body: some View {
        SettingsPage(tab: .utilities, navigation: navigation) {
            Text("Small things HeyMate does around the notch, apart from your mates. Each one has its own page with a live preview.")
                .font(DS.Fonts.bodyLarge)
                .foregroundStyle(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14)], spacing: 14) {
                card(.aiUsage, subtitle: "Rings for your coding plans on the notch", isOn: usageOn) {
                    NotchTab { NotchCompactUsage() }
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                card(.fileShelf, subtitle: "Shake a dragged file, drop it on the notch", isOn: $shakeOpensShelf) {
                    FileShelfPreview(scale: 0.7, showsFile: false)
                }
            }
        }
    }

    private func card<Preview: View>(_ tab: DesktopSettingsTab, subtitle: String, isOn: Binding<Bool>,
                                     @ViewBuilder preview: () -> Preview) -> some View {
        UtilityCard(title: tab.title, subtitle: subtitle, isOn: isOn, preview: preview()) {
            selectedTabRawValue = tab.rawValue
        }
    }
}

private struct UtilityCard<Preview: View>: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    let preview: Preview
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 0) {
            Button(action: open) {
                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: 130)
                    .background(Color(white: 0.04))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel("Open \(title)")
            Rectangle().fill(DS.Colors.hairline).frame(height: 1)
            HStack(spacing: 10) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(DS.Fonts.headline).foregroundStyle(DS.Colors.textPrimary)
                        Text(subtitle).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(DS.Colors.success)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(DS.Colors.surface1)
        .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .stroke(hovered ? Color.white.opacity(0.16) : DS.Colors.hairline, lineWidth: 1)
        )
        .offset(y: hovered ? -2 : 0)
        .animation(.easeOut(duration: 0.15), value: hovered)
        .onHover { hovered = $0 }
    }
}

// MARK: - AI usage

struct SettingsAIUsagePane: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var usage = NotchUsageStore.shared

    var body: some View {
        SettingsPage(tab: .aiUsage, navigation: navigation) {
            Text("How much of each coding plan you have used, as rings on the notch. Read from accounts signed in on this Mac; credentials go only to their provider.")
                .font(DS.Fonts.bodyLarge)
                .foregroundStyle(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            UtilityStage(caption: "Live preview: changes as you change the settings below") {
                VStack(spacing: 16) {
                    NotchTab {
                        if usage.enabled.isEmpty {
                            Text("Turn on a provider below").font(DS.Fonts.micro).foregroundStyle(DS.Colors.textTertiary)
                        } else {
                            NotchCompactUsage()
                        }
                    }
                    if !usage.enabled.isEmpty {
                        NotchUsageView(companionManager: companionManager, compact: false, onPaper: false)
                            .frame(width: 360)
                            .allowsHitTesting(false)
                        Text("Rings on the notch when idle, and the card when you hover them")
                            .font(DS.Fonts.micro).foregroundStyle(DS.Colors.textTertiary)
                    }
                }
            }

            SettingsSection("Providers", footer: "Use the arrows to change the order rings appear in.") {
                ForEach(usage.providers) { provider in
                    providerRow(provider)
                    if provider != usage.providers.last {
                        Rectangle().fill(DS.Colors.hairline).frame(height: 1).padding(.leading, 64)
                    }
                }
            }
            .settingsAnchor(.microApps)

            SettingsSection("Show") {
                SettingsToggleRow("Rings when idle", subtitle: "Keep them on the notch all day.", isOn: $usage.showsIdleUsage)
                SettingsToggleRow("Show what's left", subtitle: "\u{201C}19% left\u{201D} instead of \u{201C}81% used\u{201D}. Warning colours still follow usage.", isOn: $usage.showsRemaining)
                SettingsToggleRow("Weekly ring", subtitle: "A thin outer ring for the week.", isOn: $usage.showsWeeklyRing)
                SettingsToggleRow("Calm motion", subtitle: "No ring animation.", isOn: $usage.reducesMotion)
                SettingsRow("Ring order") {
                    Picker("Ring order", selection: $usage.ringOrder) {
                        ForEach(NotchRingOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 180)
                }
            }

            SettingsSection("Add your own source", footer: "Any JSON usage endpoint. Point at the number with a dot path like data.usage.percent, or a used and limit pair. HTTPS only, except localhost.") {
                NotchCustomSourceForm(usage: usage)
            }
        }
    }

    private func providerRow(_ provider: NotchUsageProvider) -> some View {
        let isOn = usage.enabled.contains(provider)
        return HStack(spacing: 12) {
            NotchUsageRing(provider: provider, window: isOn ? usage.headline(provider) : nil, size: 36,
                           reducesMotion: true, emphasizesBrand: true)
                .opacity(isOn ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name).font(DS.Fonts.headline).foregroundStyle(DS.Colors.textPrimary)
                Text(usage.status[provider] ?? provider.connectionDetail)
                    .font(DS.Fonts.caption).foregroundStyle(DS.Colors.textTertiary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isOn {
                Toggle("Idle ring", isOn: Binding(
                    get: { !usage.hiddenIdleProviders.contains(provider.rawValue) },
                    set: { usage.setIdleVisible($0, provider: provider) }))
                    .toggleStyle(.checkbox)
                    .font(DS.Fonts.caption)
                    .help("Show \(provider.name)'s ring on the notch when idle")
                HStack(spacing: 2) {
                    Button { usage.moveProvider(provider, offset: -1) } label: { Image(systemName: "chevron.up") }
                        .dsToolbarIconButtonStyle().help("Move \(provider.name) earlier")
                    Button { usage.moveProvider(provider, offset: 1) } label: { Image(systemName: "chevron.down") }
                        .dsToolbarIconButtonStyle().help("Move \(provider.name) later")
                }
            }
            if !provider.isBuiltIn {
                Button("Remove") { usage.removeCustom(id: provider.rawValue) }
                    .dsCapsuleButtonStyle(.quiet)
                    .help("Deletes its saved token")
            }
            Toggle(provider.name, isOn: Binding(get: { isOn }, set: { usage.setEnabled($0, provider: provider) }))
                .labelsHidden().toggleStyle(.switch).tint(DS.Colors.success)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

// MARK: - File shelf

struct SettingsFileShelfPane: View {
    @ObservedObject var navigation: SettingsNavigationModel
    @AppStorage(FileDropMouthController.enabledKey) private var shakeOpensShelf = true

    private var shelfFolder: URL {
        HeyMateDataDirectory.url.appendingPathComponent("Notch Shelf", isDirectory: true)
    }

    var body: some View {
        SettingsPage(tab: .fileShelf, navigation: navigation) {
            Text("Drag a file and give it a quick shake. The notch drops open into HeyMate's mouth; drag the file up and drop it in to chat about it or share it. Files dropped on the notch land on the shelf, ready to drag back out.")
                .font(DS.Fonts.bodyLarge)
                .foregroundStyle(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            UtilityStage(caption: "Live preview", height: 210) {
                FileShelfPreview()
                    .opacity(shakeOpensShelf ? 1 : 0.35)
            }

            SettingsSection("Behaviour") {
                SettingsToggleRow(SettingsItem.shakeToOpenShelf.title,
                                  subtitle: "A quick side-to-side while dragging any file.",
                                  item: .shakeToOpenShelf, isOn: $shakeOpensShelf)
                SettingsRow("Shelf folder", subtitle: "Files stay here until you remove them. Local files up to 25 MB.") {
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: shelfFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([shelfFolder])
                    }
                    .dsCapsuleButtonStyle(.quiet)
                }
            }
        }
    }
}
