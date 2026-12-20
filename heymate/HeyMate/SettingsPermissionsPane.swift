//
//  SettingsPermissionsPane.swift
//  HeyMate
//
//  Settings › Permissions: every macOS permission in one place, and a way
//  out when the keyboard shortcuts go quiet. What HeyMate may do with them
//  (approvals, Chrome, app notes) is on Settings › Control. That happens most after an update,
//  when macOS keeps the switch for the old build and refuses the new one.
//

import AppKit
import SwiftUI

struct SettingsPermissionsPane: View {
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var guide = PermissionGuide.shared

    @State private var repairNote: String?
    @State private var showsResetConfirmation = false
    @State private var showsTroubleshooting = false

    /// The shortcuts' event tap needs Accessibility and nothing else.
    private var shortcutsWork: Bool {
        guide.isGranted(.accessibility)
    }

    var body: some View {
        SettingsPage(tab: .permissions, navigation: navigation) {
            SetupCheckSection(navigation: navigation)
            if !shortcutsWork {
                shortcutsOffSection
            }
            SettingsSection(SetupLocalization.text("All permissions")) {
                PermissionChecklist()
                    .settingsRowInsets()
                    .settingsAnchor(.permissionList)
            }
            repairSection
        }
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
        .onChange(of: navigation.revealRequest, initial: true) { _, request in
            if request?.item == .repairShortcuts { showsTroubleshooting = true }
        }
        .onAppear { guide.startWatching() }
        .onDisappear { guide.stopWatching() }
        .confirmationDialog("Reset HeyMate's Accessibility permission?", isPresented: $showsResetConfirmation) {
            Button("Reset Accessibility", role: .destructive, action: repair)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use this only if enabling the installed HeyMate app still fails. Reset removes its current Accessibility entry; you must allow it again in System Settings.")
        }
    }

    // MARK: Shortcuts off

    private var shortcutsOffSection: some View {
        SettingsSection {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "keyboard.badge.exclamationmark")
                        .font(DS.Glyph.regular)
                        .foregroundColor(DS.Colors.warningText)
                    Text("Keyboard shortcuts are off")
                        .font(DS.Fonts.headline)
                        .foregroundColor(DS.Colors.textPrimary)
                }
                Text("⌃⌥ and the other shortcuts only work while HeyMate is in front. To hear them in every app, HeyMate needs Accessibility.")
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    step(1, "Press Open System Settings below.")
                    step(2, "Enable /Applications/HeyMate.app in the list.")
                    step(3, "Not listed? Use + to add that app, or drag it from the card below.")
                    step(4, "If macOS asks, quit and reopen HeyMate to apply the grant.")
                }
                Button("Open System Settings") {
                    Task { await guide.request(.accessibility) }
                }
                .dsCapsuleButtonStyle(.primary)
                NotchAppDropTile(
                    missingAccessibility: !guide.isGranted(.accessibility),
                    missingScreenRecording: false
                )
                .padding(.top, 4)
            }
            .settingsRowInsets()
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).")
                .font(DS.Fonts.caption.weight(.semibold))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(width: 14, alignment: .trailing)
            Text(text)
                .font(DS.Fonts.caption)
                .foregroundColor(DS.Colors.textSecondary)
        }
    }

    // MARK: Repair

    private var repairSection: some View {
        SettingsSection {
            SettingsDisclosureRow(
                "Troubleshoot keyboard shortcuts",
                subtitle: "For shortcuts that still fail after you enable Accessibility.",
                isExpanded: $showsTroubleshooting
            ) {
                SettingsDivider()
                SettingsRow(
                    SettingsItem.repairShortcuts.title,
                    subtitle: "Removes HeyMate’s current Accessibility entry so you can allow it again.",
                    systemImage: "wrench.and.screwdriver",
                    item: .repairShortcuts
                ) {
                    Button("Reset Accessibility…") { showsResetConfirmation = true }
                        .dsCapsuleButtonStyle(.secondary)
                }
                if let repairNote {
                    SettingsInlineHelp(repairNote)
                        .settingsRowContentInsets()
                        .padding(.bottom, DS.Spacing.sm)
                }
            }
        }
    }

    private func repair() {
        let didReset = MacPermissions.resetAndRequestAccessibility()
        PermissionGuide.markAsked(.accessibility)
        repairNote = didReset
            ? "Done. Allow HeyMate in the prompt, or switch it on in System Settings."
            : "Couldn't clear the old entry. In System Settings, select HeyMate, press −, then add it again with +."
        Task { await guide.refresh() }
    }
}
