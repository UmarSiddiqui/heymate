//
//  SettingsLookPane.swift
//  HeyMate
//
//  Settings › Look & notch: how HeyMate looks beside the pointer and at the
//  notch. Appearance used to open General, and the Notch page held one
//  switch; together they are one page.
//

import SwiftUI

struct SettingsLookPane: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var presencePreferences = AppPresencePreferences.shared

    @AppStorage(NotchCompanionController.hoverOpensCardPreferenceKey) private var hoverOpensCard = true
    @AppStorage(CompanionAppearancePreference.idleAnimationsKey) private var idleAnimations = true
    @AppStorage(CompanionAppearancePreference.floatingAgentsKey) private var floatingAgents = true
    @AppStorage(ReplyFollowUps.preferenceKey) private var suggestReplyFollowUps = true

    var body: some View {
        SettingsPage(tab: .notch, navigation: navigation) {
            appearanceSection
            notchSection
        }
    }

    private var appearanceSection: some View {
        SettingsSection("Appearance") {
            SettingsRow(
                SettingsItem.accentColor.title,
                subtitle: currentSwatchName,
                item: .accentColor
            ) {
                SettingsAccentSwatches(companionManager: companionManager)
            }
            SettingsDivider()
            SettingsToggleRow(
                SettingsItem.cursorCompanion.title,
                subtitle: "Show HeyMate beside the pointer.",
                item: .cursorCompanion,
                isOn: Binding(
                    get: { companionManager.isCursorCompanionEnabled },
                    set: { companionManager.setCursorCompanionEnabled($0) }
                )
            )
            SettingsDivider()
            SettingsToggleRow("Idle character animation", isOn: $idleAnimations)
            SettingsDivider()
            SettingsToggleRow("Floating agent cards", isOn: $floatingAgents)
        }
    }

    private var notchSection: some View {
        SettingsSection("Notch") {
            SettingsToggleRow(SettingsItem.hoverOpensCard.title, item: .hoverOpensCard, isOn: $hoverOpensCard)
            SettingsDivider()
            SettingsToggleRow("Suggest follow-ups", subtitle: "Short next questions under a reply.", isOn: $suggestReplyFollowUps)
                .onChange(of: suggestReplyFollowUps) { _, _ in companionManager.resetReplyFollowUpPause() }
            SettingsDivider()
            SettingsRow(
                SettingsItem.noNotchPlacement.title,
                subtitle: "On a Mac or display without a notch.",
                item: .noNotchPlacement
            ) {
                DSSegmentedControl(
                    accessibilityTitle: SettingsItem.noNotchPlacement.title,
                    selection: $presencePreferences.noNotchPlacement,
                    segments: NoNotchPlacement.allCases.map { DSSegment(value: $0, title: $0.title) }
                )
            }
        }
    }

    private var currentSwatchName: String {
        AppTheme.swatches.first {
            $0.hex.caseInsensitiveCompare(companionManager.themeColorHex) == .orderedSame
        }?.name ?? "Signal"
    }
}

struct NotchCustomSourceForm: View {
    @ObservedObject var usage: NotchUsageStore
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var headerName = "Authorization"
    @State private var glyph = "generic"
    @State private var percentPath = ""
    @State private var usedPath = ""
    @State private var limitPath = ""
    @State private var resetPath = ""

    private var spec: NotchCustomProviderSpec {
        NotchCustomProviderSpec(id: "custom.\(UUID().uuidString.prefix(8).lowercased())", name: name, url: url, glyph: glyph,
                                headerName: headerName, percentPath: percentPath, usedPath: usedPath,
                                limitPath: limitPath, resetPath: resetPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Name", "My gateway", $name)
            field("Usage URL", "https://example.com/api/usage", $url)
            SecureField("Token (optional)", text: $token).textFieldStyle(.roundedBorder)
            field("Auth header", "Authorization", $headerName)
            field("Percent used path", "data.usage.percent", $percentPath)
            HStack {
                field("Or used path", "data.used", $usedPath)
                field("Limit path", "data.limit", $limitPath)
            }
            field("Reset time path (optional)", "data.resets_at", $resetPath)
            HStack {
                Picker("Logo", selection: $glyph) {
                    ForEach(NotchGlyphOutline.choices, id: \.key) { Text($0.name).tag($0.key) }
                }.frame(maxWidth: 220)
                Spacer()
                Button("Add source") {
                    usage.addCustom(spec, token: token)
                    name = ""; url = ""; token = ""; percentPath = ""; usedPath = ""; limitPath = ""; resetPath = ""; glyph = "generic"
                }
                .dsCapsuleButtonStyle(.secondary).disabled(!spec.isValid)
            }
        }
        .settingsRowInsets()
    }

    private func field(_ title: String, _ prompt: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text(prompt)).textFieldStyle(.roundedBorder).autocorrectionDisabled()
    }
}
