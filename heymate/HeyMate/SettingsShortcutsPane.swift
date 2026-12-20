//
//  SettingsShortcutsPane.swift
//  HeyMate
//
//  Settings › Shortcuts: the hold-to-talk keys and the double-tap keys,
//  with a warning when two roles share a combo and a way back to the
//  shipped defaults.
//

import SwiftUI

struct SettingsShortcutsPane: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var navigation: SettingsNavigationModel

    // The double-tap accessors are plain statics, so the pickers bind to
    // State and write back on change.
    @State private var isTextDoubleTapEnabled = ModifierDoubleTapPreferences.isTextShortcutEnabled
    @State private var textDoubleTapShortcut = ModifierDoubleTapPreferences.textShortcut
    @State private var isHandsFreeDoubleTapEnabled = ModifierDoubleTapPreferences.isHandsFreeShortcutEnabled
    @State private var handsFreeDoubleTapShortcut = ModifierDoubleTapPreferences.handsFreeShortcut

    @State private var isConfirmingRestore = false

    var body: some View {
        SettingsPage(tab: .shortcuts, navigation: navigation) {
            holdToTalkSection
            doubleTapSection
            restoreSection
        }
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
        .onChange(of: isTextDoubleTapEnabled) { _, newValue in
            ModifierDoubleTapPreferences.isTextShortcutEnabled = newValue
        }
        .onChange(of: textDoubleTapShortcut) { _, newValue in
            ModifierDoubleTapPreferences.textShortcut = newValue
        }
        .onChange(of: isHandsFreeDoubleTapEnabled) { _, newValue in
            ModifierDoubleTapPreferences.isHandsFreeShortcutEnabled = newValue
        }
        .onChange(of: handsFreeDoubleTapShortcut) { _, newValue in
            ModifierDoubleTapPreferences.handsFreeShortcut = newValue
        }
    }

    // MARK: Hold to talk

    private var assignments: [SettingsShortcutRole: PushToTalkShortcut.Option] {
        [
            .talk: companionManager.talkShortcutOption,
            .chat: companionManager.chatShortcutOption,
            .dictate: companionManager.dictateShortcutOption
        ]
    }

    private func binding(for role: SettingsShortcutRole) -> Binding<PushToTalkShortcut.Option> {
        switch role {
        case .talk: return $companionManager.talkShortcutOption
        case .chat: return $companionManager.chatShortcutOption
        case .dictate: return $companionManager.dictateShortcutOption
        }
    }

    private func subtitle(for role: SettingsShortcutRole) -> String {
        switch role {
        case .talk: return SetupLocalization.text("Hold and ask about anything on your screen. Drag while holding to circle part of it.")
        case .chat: return SetupLocalization.text("Open notch chat. If a connection suggestion is showing, focus it first.")
        case .dictate: return SetupLocalization.text("Hold to type what you say into the field you're in.")
        }
    }

    private static let shortcutOptions: [DSMenuOption<PushToTalkShortcut.Option>] =
        PushToTalkShortcut.Option.allOptions.map {
            DSMenuOption(value: $0, title: KeyCapSymbols.menuTitle(for: $0.keyCapsuleLabels, words: $0.displayText))
        }

    private var holdToTalkSection: some View {
        let conflicts = SettingsShortcutRole.conflictingRoles(in: assignments)
        return SettingsSection(SetupLocalization.text("Hold to talk")) {
            ForEach(Array(SettingsShortcutRole.allCases.enumerated()), id: \.element) { index, role in
                if index > 0 {
                    SettingsDivider()
                }
                VStack(alignment: .leading, spacing: 0) {
                    SettingsRow(
                        role.item.title,
                        subtitle: subtitle(for: role),
                        item: role.item
                    ) {
                        HStack(spacing: DS.Spacing.sm) {
                            KeyCapsView(labels: binding(for: role).wrappedValue.keyCapsuleLabels)
                            DSMenuPicker(
                                accessibilityTitle: role.item.title,
                                selection: binding(for: role),
                                options: Self.shortcutOptions,
                                placeholder: ""
                            )
                        }
                    }
                    if conflicts.contains(role) {
                        SettingsInlineHelp(conflictMessage(for: role), tone: .attention)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .settingsRowContentInsets()
                    }
                    if assignments[role] == .function, !GlobeKeySetting.doesNothing {
                        SettingsNotice(
                            text: SetupLocalization.text("When you let go of fn, macOS may also open emoji or switch keyboards. In Keyboard settings, set “Press 🌐 key to” to Do Nothing."),
                            tone: .attention,
                            actionTitle: SetupLocalization.text("Open Keyboard Settings"),
                            action: { GlobeKeySetting.openKeyboardSettings() }
                        )
                        .settingsRowContentInsets()
                    }
                    if NSWorkspace.shared.isVoiceOverEnabled, assignments[role]?.usesVoiceOverModifiers == true {
                        SettingsInlineHelp(
                            SetupLocalization.text("VoiceOver uses Control and Option. Choose another shortcut while VoiceOver is on."),
                            tone: .attention
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsRowContentInsets()
                    }
                }
            }
        }
    }

    private func conflictMessage(for role: SettingsShortcutRole) -> String {
        let option = assignments[role]
        let others = SettingsShortcutRole.allCases
            .filter { $0 != role && assignments[$0] == option }
            .map { $0.item.title }
        let list = ListFormatter.localizedString(byJoining: others)
        return SetupLocalization.format("Also used by %@. Pick a different key combination for one of these actions.", list)
    }

    // MARK: Double tap

    private static let doubleTapOptions: [DSMenuOption<ModifierDoubleTapShortcut>] =
        ModifierDoubleTapShortcut.allCases.map {
            DSMenuOption(value: $0, title: KeyCapSymbols.menuTitle(for: $0.keyCapsuleLabels, words: $0.displayText))
        }

    private var doubleTapSection: some View {
        SettingsSection(SetupLocalization.text("Double-tap")) {
            SettingsToggleRow(
                SettingsItem.doubleTapText.title,
                item: .doubleTapText,
                isOn: $isTextDoubleTapEnabled
            )
            if isTextDoubleTapEnabled {
                SettingsPickerRow(
                    SetupLocalization.text("Keys"),
                    selection: $textDoubleTapShortcut,
                    options: Self.doubleTapOptions
                )
                .padding(.leading, DS.SettingsLayout.rowHorizontalPadding)
            }

            SettingsDivider()

            SettingsToggleRow(
                SettingsItem.doubleTapHandsFree.title,
                subtitle: SetupLocalization.text("Ends when you stop speaking."),
                item: .doubleTapHandsFree,
                isOn: $isHandsFreeDoubleTapEnabled
            )
            if isHandsFreeDoubleTapEnabled {
                SettingsPickerRow(
                    SetupLocalization.text("Keys"),
                    selection: $handsFreeDoubleTapShortcut,
                    options: Self.doubleTapOptions
                )
                .padding(.leading, DS.SettingsLayout.rowHorizontalPadding)
            }
        }
    }

    // MARK: Restore

    private var isEverythingDefault: Bool {
        SettingsShortcutRole.allCases.allSatisfy { assignments[$0] == $0.defaultOption }
            && isTextDoubleTapEnabled == SettingsDoubleTapDefaults.isTextEnabled
            && textDoubleTapShortcut == SettingsDoubleTapDefaults.textShortcut
            && isHandsFreeDoubleTapEnabled == SettingsDoubleTapDefaults.isHandsFreeEnabled
            && handsFreeDoubleTapShortcut == SettingsDoubleTapDefaults.handsFreeShortcut
    }

    private var restoreSection: some View {
        SettingsSection {
            SettingsRow(
                SettingsItem.restoreShortcuts.title,
                subtitle: SetupLocalization.text(isEverythingDefault
                    ? "You're using the shipped shortcuts."
                    : "Back to the shipped keys, with double-taps off."),
                item: .restoreShortcuts
            ) {
                Button(SetupLocalization.text("Restore shortcut defaults…")) { isConfirmingRestore = true }
                    .dsCapsuleButtonStyle(.secondary)
                    .disabled(isEverythingDefault)
            }
        }
        .confirmationDialog(
            SetupLocalization.text("Restore the default shortcuts?"),
            isPresented: $isConfirmingRestore,
            titleVisibility: .visible
        ) {
            Button(SetupLocalization.text("Restore defaults"), action: restoreDefaults)
            Button(SetupLocalization.text("Cancel"), role: .cancel) {}
        } message: {
            Text(SetupLocalization.text("Every hold-to-talk key goes back to the shipped combo, and both double-taps turn off."))
        }
    }

    private func restoreDefaults() {
        for role in SettingsShortcutRole.allCases {
            binding(for: role).wrappedValue = role.defaultOption
        }
        isTextDoubleTapEnabled = SettingsDoubleTapDefaults.isTextEnabled
        textDoubleTapShortcut = SettingsDoubleTapDefaults.textShortcut
        isHandsFreeDoubleTapEnabled = SettingsDoubleTapDefaults.isHandsFreeEnabled
        handsFreeDoubleTapShortcut = SettingsDoubleTapDefaults.handsFreeShortcut
    }
}

// MARK: - Key caps

/// Mac modifier glyphs for the words shortcuts are stored as.
enum KeyCapSymbols {
    static func symbol(for label: String) -> String {
        switch label.lowercased() {
        case "ctrl", "control": return "⌃"
        case "option", "opt", "alt": return "⌥"
        case "command", "cmd": return "⌘"
        case "shift": return "⇧"
        case "fn": return "fn"
        case "space": return "Space"
        default: return label
        }
    }

    /// "⌃⌥  ctrl + option" so the menu reads at a glance and still says it.
    static func menuTitle(for labels: [String], words: String) -> String {
        let glyphs = labels
            .filter { $0 != "×2" }
            .map(symbol(for:))
            .joined()
        return "\(glyphs)   \(words)"
    }
}

/// The current combo drawn as keyboard keys.
struct KeyCapsView: View {
    let labels: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                if label == "×2" {
                    Text("×2")
                        .font(DS.Fonts.caption.weight(.semibold))
                        .foregroundColor(DS.Colors.textTertiary)
                } else {
                    Text(KeyCapSymbols.symbol(for: label))
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundColor(DS.Colors.textPrimary)
                        .frame(minWidth: 26, minHeight: 24)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(DS.Colors.surface3)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.25), radius: 0, y: 1)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(labels.joined(separator: " "))
    }
}
